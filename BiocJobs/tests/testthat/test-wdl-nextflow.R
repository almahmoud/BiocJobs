## WDL and Nextflow generators.

test_that("wdlTask renders a complete task", {
    text <- wdlTask(toy_job(), image = "example/image:1")
    expect_match(text, "^version 1\\.0\\n", perl = TRUE)
    expect_match(text, "task toy_normalize \\{")
    expect_match(text, "File matrix", fixed = TRUE)
    expect_match(text, "String method = \"log2\"", fixed = TRUE)
    expect_match(text, "Boolean center = false", fixed = TRUE)
    ## float renders as String for exact pass-through
    expect_match(text, "String pseudocount = \"1\"", fixed = TRUE)
    ## values are single-quote-escaped against shell breakage/injection
    expect_match(text, "--matrix '~{sub(matrix, \"'\", \"'", fixed = TRUE)
    expect_match(text, "--normalized 'normalized.tsv'", fixed = TRUE)
    expect_match(text, "File normalized = \"normalized.tsv\"", fixed = TRUE)
    expect_match(text, "docker: \"example/image:1\"", fixed = TRUE)
    expect_match(text, "cpu: 1", fixed = TRUE)
    expect_match(text, "memory: \"1 GB\"", fixed = TRUE)
    expect_match(text, "One of: log2, zscore, none", fixed = TRUE)
    ## Balanced braces.
    expect_identical(lengths(regmatches(text, gregexpr("\\{", text))),
                     lengths(regmatches(text, gregexpr("\\}", text))))
})

test_that("required options have no WDL default; optional inputs guarded", {
    spec <- toy_spec_list()
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "factor", type = "string", required = TRUE, label = "Factor")
    spec$inputs[[1L]]$required <- FALSE
    text <- wdlTask(as_job(spec), image = "x/y:1")
    expect_match(text, "String factor\\n")
    expect_match(text, "File? matrix", fixed = TRUE)
    expect_match(text, "if defined(matrix)", fixed = TRUE)
})

test_that("Nextflow leaves out an optional file input passed as []", {
    spec <- toy_spec_list()
    spec$inputs[[1L]]$required <- FALSE
    job <- as_job(spec)
    nf <- .nextflowModule(job, image = "x/y:1")
    expect_match(nf, "def _args_matrix = matrix ? \"--matrix ${matrix}\" : ''\n",
                 fixed = TRUE)
    expect_match(nf, "    ${_args_matrix} \\\\\n", fixed = TRUE)
    expect_match(nf, "optional; [] leaves it out", fixed = TRUE)
    shell <- strsplit(nf, '"""', fixed = TRUE)[[1L]][2L]
    expect_false(grepl("--matrix", shell, fixed = TRUE))
    expect_match(.nextflowReadme(job, "biocjobs", "x/y:1", meta = TRUE),
                 "Pass `[]` for an optional file input", fixed = TRUE)
})

test_that("writeNextflowModule refuses a dir that is a file", {
    f <- tempfile(fileext = ".nf")
    file.create(f)
    expect_error(writeNextflowModule(toy_job(), f, image = "x/y:1"),
                 "is a file")
})

test_that(".nextflowModule renders a complete process", {
    text <- .nextflowModule(toy_job(), image = "example/image:1")
    expect_match(text, "process TOY_NORMALIZE \\{")
    expect_match(text, "container 'example/image:1'", fixed = TRUE)
    ## nf-core style: files and options in one meta-led tuple, outputs
    ## carry meta. Files keep their own names (no `name:`).
    expect_match(text, paste0("tuple val(meta), ",
                              "path(matrix, stageAs: 'inputs/*'), ",
                              "val(method), val(center), val(pseudocount)\n"),
                 fixed = TRUE)
    expect_false(grepl("name:", text, fixed = TRUE))
    expect_false(grepl("\n    val ", text))
    expect_match(text, "// method: ", fixed = TRUE)    # per-element comment
    expect_match(text, "tuple val(meta), path('normalized.tsv'), emit: normalized",
                 fixed = TRUE)
    ## The tag names the unit of work, not the process.
    expect_match(text, "tag \"${meta.id}\"", fixed = TRUE)
    expect_false(grepl("tag \"toy-normalize\"", text, fixed = TRUE))
    ## No Groovy in the shell string: file paths are left to Nextflow's own
    ## shell escaping, option values are single-quoted.
    expect_match(text, "--matrix ${matrix} ", fixed = TRUE)
    expect_false(grepl("'${matrix}'", text, fixed = TRUE))
    expect_match(text, "--method '${method}'", fixed = TRUE)
    expect_false(grepl("replace(", text, fixed = TRUE))
    expect_match(text, "--normalized 'normalized.tsv'", fixed = TRUE)
    expect_match(text, "cpus 1", fixed = TRUE)
    expect_match(text, "memory '1 GB'", fixed = TRUE)
    ## Continuations are groovy-escaped double backslashes.
    expect_match(text, "\\\\\\\\\\n", perl = TRUE)
    ## Stub touches every output.
    expect_match(text, "stub:", fixed = TRUE)
    expect_match(text, "touch 'normalized.tsv'", fixed = TRUE)
})

test_that("Nextflow inputs stage under inputs/ so outputs cannot clobber them", {
    ## Inputs are symlinks: staged in the work directory root, an input file
    ## named like an output (a previous normalized.tsv passed back in) would
    ## be overwritten at its source when the job writes that output.
    for (meta in c(TRUE, FALSE)) {
        text <- .nextflowModule(toy_job(), image = "x/y:1", meta = meta)
        paths <- regmatches(text, gregexpr("path\\([a-z_]+[^)]*\\)", text))[[1L]]
        expect_identical(paths, "path(matrix, stageAs: 'inputs/*')")
    }
})

test_that("Nextflow file inputs are left to Nextflow's shell escaping", {
    ## Nextflow escapes a path interpolated into a script ('my file.tsv'
    ## becomes my\ file.tsv); quoting it again would hand R the backslash.
    for (meta in c(TRUE, FALSE)) {
        text <- .nextflowModule(toy_job(), image = "x/y:1", meta = meta)
        expect_match(text, "    --matrix ${matrix} \\\\\n", fixed = TRUE)
        expect_match(text, "    --method '${method}' \\\\\n", fixed = TRUE)
    }
})

test_that("wdlTask writes its file", {
    wdl <- tempfile(fileext = ".wdl")
    wdlTask(toy_job(), file = wdl)
    expect_true(file.exists(wdl))
    expect_match(readLines(wdl)[1], "version 1.0", fixed = TRUE)
})

test_that("generators sanitize illegal target identifiers", {
    spec <- toy_spec_list()
    spec$name <- "10x-demux"                    # leading digit
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "in", type = "string", default = "x", label = "reserved word")
    ## A Nextflow module name cannot start with a digit (see the
    ## writeNextflowModule() refusals), so only the reserved word applies.
    nf <- .nextflowModule(as_job(spec), image = "x/y:1")
    expect_match(nf, "val(in_)", fixed = TRUE)              # mangled var
    expect_match(nf, "--in ", fixed = TRUE)                 # flag stays literal

    wdl <- wdlTask(as_job(spec), image = "x/y:1")
    expect_match(wdl, "task job_10x_demux", fixed = TRUE)   # valid WDL name
    expect_match(wdl, "String in_", fixed = TRUE)           # 'in' is WDL-reserved too
})

test_that("WDL escapes shell metacharacters and placeholder introducers", {
    spec <- toy_spec_list()
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "note", type = "string", default = "a ~{x} b", label = "n")
    wdl <- wdlTask(as_job(spec), image = "x/y:1")
    ## ~{ in a default is neutralized so the WDL still loads.
    expect_false(grepl('= "a ~{x} b"', wdl, fixed = TRUE))
    expect_match(wdl, "u007E", fixed = TRUE)
    ## every String value on the command line is sub()-escaped.
    expect_match(wdl, "sub(note", fixed = TRUE)
})

test_that("meta = FALSE emits plain paths and tags the first input file", {
    text <- .nextflowModule(toy_job(), image = "x/y:1", meta = FALSE)
    expect_match(text, paste0("tuple path(matrix, stageAs: 'inputs/*'), ",
                              "val(method), val(center), val(pseudocount)\n"),
                 fixed = TRUE)
    expect_match(text, "path 'normalized.tsv', emit: normalized", fixed = TRUE)
    expect_match(text, "tag \"${matrix.name}\"", fixed = TRUE)
    expect_false(grepl("meta", text, fixed = TRUE))
})

test_that("a job with no file inputs still tags and declares meta", {
    spec <- toy_spec_list()
    spec$inputs <- list()
    text <- .nextflowModule(as_job(spec), image = "x/y:1")
    expect_match(text, "tuple val(meta)", fixed = TRUE)
    expect_match(text, "tag \"${meta.id}\"", fixed = TRUE)
    ## Without meta there is no file to name, so fall back to the job name.
    plain <- .nextflowModule(as_job(spec), image = "x/y:1", meta = FALSE)
    expect_match(plain, "tag \"toy-normalize\"", fixed = TRUE)
})

test_that("a parameter named meta does not collide with the meta map", {
    spec <- toy_spec_list()
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "meta", type = "string", default = "x", label = "Meta")
    text <- .nextflowModule(as_job(spec), image = "x/y:1")
    expect_match(text, "val(meta_)", fixed = TRUE)  # mangled variable
    expect_match(text, "--meta ", fixed = TRUE)     # flag stays literal
})

test_that("writeNextflowModule writes the registry module layout", {
    dir <- file.path(tempfile("nfmod_"), "toy-normalize")
    writeNextflowModule(toy_job(), dir, image = "x/y:1")
    expect_setequal(list.files(dir), c("main.nf", "meta.yml", "README.md"))
    expect_identical(paste(readLines(file.path(dir, "main.nf")),
                           collapse = "\n"),
                     .nextflowModule(toy_job(), image = "x/y:1"))
    meta <- yaml::read_yaml(file.path(dir, "meta.yml"))
    expect_identical(meta$name, "biocjobs/toy-normalize")
    expect_identical(meta$version, "1.0.0")
    expect_identical(meta$license, "MIT")
    ## One input tuple, as in main.nf: meta, the files, then the options.
    expect_length(meta$input, 1L)
    expect_identical(vapply(meta$input[[1L]], `[[`, "", "name"),
                     c("meta", "matrix", "method", "center", "pseudocount"))
    expect_identical(vapply(meta$input[[1L]], `[[`, "", "type"),
                     c("map", "file", "string", "boolean", "float"))
    expect_identical(unlist(meta$input[[1L]][[3L]]$enum),
                     c("log2", "zscore", "none"))
    expect_identical(meta$output[[1L]][[2L]]$pattern, "normalized.tsv")
    readme <- readLines(file.path(dir, "README.md"))
    expect_true(any(grepl("include { TOY_NORMALIZE } from",
                          readme, fixed = TRUE)))
    ## The usage example passes the one tuple.
    expect_true(any(grepl("^        \\[$", readme)))
    expect_true(any(grepl("[id: 'sample1'],", readme, fixed = TRUE)))
    ## Options show their spec defaults as literals, never a params value
    ## that may be null.
    expect_true(any(grepl("file(params.matrix),", readme, fixed = TRUE)))
    expect_true(any(grepl("^            'log2',$", readme)))
    expect_true(any(grepl("^            1$", readme)))
    expect_false(any(grepl("params.pseudocount", readme, fixed = TRUE)))
})

test_that("writeNextflowModule follows meta = FALSE and the namespace", {
    dir <- file.path(tempfile("nfmod_"), "toy-normalize")
    writeNextflowModule(toy_job(), dir, image = "x/y:1", meta = FALSE,
                        namespace = "mylab")
    meta <- yaml::read_yaml(file.path(dir, "meta.yml"))
    expect_identical(meta$name, "mylab/toy-normalize")
    expect_identical(vapply(meta$input[[1L]], `[[`, "", "name"),
                     c("matrix", "method", "center", "pseudocount"))
    expect_identical(meta$output[[1L]]$name, "normalized")
})

test_that("writeNextflowModule rejects what the registry schema would", {
    dir <- file.path(tempfile("nfmod_"), "toy")
    spec <- toy_spec_list()
    spec$version <- "1"
    expect_error(writeNextflowModule(as_job(spec), dir, image = "x/y:1"),
                 "version '1' is not semantic")
    spec <- toy_spec_list()
    spec$name <- "toy.norm"
    expect_error(writeNextflowModule(as_job(spec), dir, image = "x/y:1"),
                 "job 'toy.norm': a Nextflow module name must start")
    ## A valid job name that `include { X } from 'ns/name'` still rejects.
    spec$name <- "10x-demux"
    expect_error(writeNextflowModule(as_job(spec), dir, image = "x/y:1"),
                 "job '10x-demux': a Nextflow module name", fixed = TRUE)
    for (ns in c("my lab", "MyLab", ".lab", "-lab"))
        expect_error(writeNextflowModule(toy_job(), dir, image = "x/y:1",
                                         namespace = ns),
                     sprintf("namespace '%s'", ns), fixed = TRUE)
    spec <- toy_spec_list()
    spec$citations <- list(list(doi = "https://example.org/paper"))
    expect_error(writeNextflowModule(as_job(spec), dir, image = "x/y:1"),
                 "citation DOI")
    expect_false(dir.exists(dir))
})

test_that("writeNextflowModule writes the bare form of a URL DOI", {
    dir <- file.path(tempfile("nfmod_"), "toy")
    spec <- toy_spec_list()
    for (doi in c("https://doi.org/10.1186/s13059-014-0550-8",
                  "doi:10.1186/s13059-014-0550-8")) {
        spec$citations <- list(list(doi = doi))
        writeNextflowModule(as_job(spec), dir, image = "x/y:1")
        meta <- yaml::read_yaml(file.path(dir, "meta.yml"))
        expect_identical(meta$tools[[1L]][[1L]]$doi,
                         "10.1186/s13059-014-0550-8")
    }
    ## The first citation that has a DOI, not only the first citation.
    spec$citations <- list(list(bibtex = "@misc{x, title = {X}}"),
                           list(doi = "10.1000/182"))
    writeNextflowModule(as_job(spec), dir, image = "x/y:1")
    meta <- yaml::read_yaml(file.path(dir, "meta.yml"))
    expect_identical(meta$tools[[1L]][[1L]]$doi, "10.1000/182")
})

test_that("writeNextflowModule handles a job without inputs or options", {
    spec <- toy_spec_list()
    spec$inputs <- list()
    spec$options <- list()
    dir <- file.path(tempfile("nfmod_"), "toy")
    writeNextflowModule(as_job(spec), dir, image = "x/y:1", meta = FALSE)
    expect_true(file.exists(file.path(dir, "README.md")))
    ## An empty input: block does not parse, so there is none.
    nf <- readLines(file.path(dir, "main.nf"))
    expect_false(any(grepl("input:", nf, fixed = TRUE)))
    expect_true(any(grepl("output:", nf, fixed = TRUE)))
})

## ---- HTCondor ----

test_that("htcondorSubmit renders a submit description", {
    text <- htcondorSubmit(toy_job(), image = "example/image:1")
    expect_match(text, "universe                = container", fixed = TRUE)
    expect_match(text, "container_image         = docker://example/image:1",
                 fixed = TRUE)
    expect_match(text, "executable              = toy-normalize.sh", fixed = TRUE)
    expect_match(text, "transfer_input_files    = matrix.tsv", fixed = TRUE)
    expect_match(text, "transfer_output_files   = normalized.tsv", fixed = TRUE)
    expect_match(text, "request_cpus            = 1", fixed = TRUE)
    expect_match(text, "request_memory          = 1GB", fixed = TRUE)
    expect_match(text, "request_disk            = 1GB", fixed = TRUE)
    expect_match(text, "queue 1", fixed = TRUE)
})

test_that("the executable script is written beside the submit file", {
    dir <- tempfile("condor_"); dir.create(dir)
    sub <- file.path(dir, "toy-normalize.sub")
    htcondorSubmit(toy_job(), image = "x/y:1", file = sub)
    sh <- file.path(dir, "toy-normalize.sh")
    expect_true(all(file.exists(sub, sh)))
    script <- readLines(sh)
    expect_identical(script[1L], "#!/bin/bash")
    expect_true(any(grepl("set -euo pipefail", script, fixed = TRUE)))
    ## Files are referenced by basename: HTCondor transfers them flat.
    expect_true(any(grepl("--matrix 'matrix.tsv'", script, fixed = TRUE)))
    expect_true(any(grepl("--normalized 'normalized.tsv'", script,
                          fixed = TRUE)))
    ## Spec defaults are written in.
    expect_true(any(grepl("--method 'log2'", script, fixed = TRUE)))
    expect_true(any(grepl("--center 'false'", script, fixed = TRUE)))
    ## The script is executable, as HTCondor requires.
    expect_identical(as.character(file.mode(sh)), "755")
})

test_that("required options without a default become placeholders", {
    spec <- toy_spec_list()
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "factor", type = "string", required = TRUE, label = "Factor")
    dir <- tempfile("condor_"); dir.create(dir)
    htcondorSubmit(as_job(spec), image = "x/y:1",
                   file = file.path(dir, "toy-normalize.sub"))
    script <- readLines(file.path(dir, "toy-normalize.sh"))
    expect_true(any(grepl("--factor '{{options.factor}}'", script,
                          fixed = TRUE)))
    ## Supplying the value replaces the placeholder. The script is named
    ## after the job, matching the submit file's `executable` line, whatever
    ## the submit file itself is called.
    dir2 <- tempfile("condor_"); dir.create(dir2)
    htcondorSubmit(as_job(spec), image = "x/y:1",
                   options = list(factor = "condition"),
                   file = file.path(dir2, "renamed.sub"))
    expect_true(any(grepl("--factor 'condition'",
                          readLines(file.path(dir2, "toy-normalize.sh")),
                          fixed = TRUE)))
})

test_that("option values containing quotes cannot break the script", {
    spec <- toy_spec_list()
    spec$options[[length(spec$options) + 1L]] <- list(
        name = "note", type = "string", default = "a'b", label = "Note")
    dir <- tempfile("condor_"); dir.create(dir)
    htcondorSubmit(as_job(spec), image = "x/y:1",
                   file = file.path(dir, "toy-normalize.sub"))
    sh <- file.path(dir, "toy-normalize.sh")
    expect_true(any(grepl("--note 'a'\\''b'", readLines(sh), fixed = TRUE)))
    ## The rendered script is valid bash.
    skip_if(Sys.which("bash") == "")
    expect_identical(system2("bash", c("-n", shQuote(sh))), 0L)
})

test_that("registry images get a transport prefix, paths do not", {
    ## Without docker://, HTCondor reads the reference as a path to an image
    ## file: it transfers it as an input and drops the registry prefix.
    text <- htcondorSubmit(toy_job(), image = "bioconductor/foo:RELEASE_3_23")
    expect_match(text,
                 "container_image         = docker://bioconductor/foo:RELEASE_3_23",
                 fixed = TRUE)
    ## An explicit transport, an absolute path and a .sif file are left alone.
    for (img in c("docker://x/y:1", "oras://x/y:1", "/images/y.sif",
                  "./y.sif")) {
        out <- htcondorSubmit(toy_job(), image = img)
        expect_match(out, paste0("container_image         = ", img),
                     fixed = TRUE)
    }
})
