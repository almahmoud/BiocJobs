## Nextflow target.
##
## A job maps onto a DSL2 process in its own module file: declared file
## inputs become a single nf-core style `tuple val(meta), path(...)` input,
## options become `val` inputs, outputs are emitted under stable names
## carrying `meta` through, and resources map to process directives.  The
## script block runs the same self-locating
## `Rscript -e 'BiocJobs::execJob(...)'` command used by every other target,
## and a stub block makes the module testable with `nextflow run -stub` in
## environments without R.

.nextflowProcessName <- function(job) {
    name <- toupper(gsub("[^A-Za-z0-9_]", "_", as.character(job$name)))
    if (!grepl("^[A-Za-z]", name))    # a leading digit is not a legal name
        name <- paste0("JOB_", name)
    name
}

## Groovy reserved words that would be illegal as a process input variable.
.NF_RESERVED <- c("as", "assert", "break", "case", "catch", "class", "const",
                  "continue", "def", "default", "do", "else", "enum",
                  "extends", "false", "finally", "for", "goto", "if",
                  "implements", "import", "in", "instanceof", "interface",
                  "native", "new", "null", "package", "private", "protected",
                  "public", "return", "static", "strictfp", "super", "switch",
                  "synchronized", "this", "throw", "throws", "trait",
                  "transient", "true", "try", "val", "var", "void", "volatile",
                  "while", "path", "tuple", "env", "stdin", "stdout", "meta")

## A Groovy-safe input variable name; the emitted --flag keeps the original.
.nfVar <- function(name)
    if (name %in% .NF_RESERVED) paste0(name, "_") else name

## Escape a value for a bash single-quoted argument inside a Groovy string:
## '${(value as String).replace("'", "'\\''")}'.
.nfSquote <- function(var) {
    sq <- "'"; dq <- '"'; bs <- "\\"
    ## Groovy collapses \\' in a double-quoted string to ', so the
    ## replacement needs a doubled backslash to survive as one \ at runtime.
    paste0(sq, "${(", var, " as String).replace(",
           dq, sq, dq, ", ", dq, sq, bs, bs, sq, sq, dq, ")}", sq)
}

#' Generate a Nextflow DSL2 module from a job
#'
#' Produces a self-contained Nextflow module file with one process.
#' Options become `val` inputs (pass `params.<name>`-style values, or
#' channel values from the calling workflow), and a `stub` block is
#' included so pipelines can be smoke-tested with `-stub-run`.
#'
#' By default the module follows the nf-core convention: the job's
#' file inputs travel together in one `tuple val(meta), path(...)`
#' input led by a `meta` map, every output is emitted as
#' `tuple val(meta), path(...)` so that map flows on to the next
#' process, and the process `tag` is `${meta.id}`.
#' Input files are staged (symlinked) into the work directory as
#' `<input name>.<format extension>`, e.g. `counts.tsv`, whatever their
#' original file names.
#' Passing `meta = FALSE` emits plain `path` inputs and tags with the
#' first input file's name instead, for pipelines without meta maps.
#'
#' @param job A `BiocJob` object, or path to a job YAML file.
#' @param image Container image; defaults to the job's `container` field,
#'   then to the current Bioconductor docker image.
#' @param file Optional path; when supplied the module text is written
#'   there.
#' @param meta Emit nf-core style `meta` maps (default `TRUE`).
#' @return The module text as a character scalar, invisibly when `file` is
#'   given.
#' @examples
#' toy <- system.file("examples", "toy", package = "BiocJobs")
#' job <- readJob(file.path(toy, "inst", "biocjobs", "toy-normalize.yaml"))
#'
#' nf <- nextflowModule(job)
#'
#' ## The process header: resource directives and container come from the
#' ## specification, file inputs become `path`, options become `val`.
#' lines <- strsplit(nf, "\n", fixed = TRUE)[[1]]
#' cat(head(lines, 20), sep = "\n")
#'
#' ## Outputs are emitted under their declared names, so a calling
#' ## workflow refers to them as TOY_NORMALIZE.out.normalized, and carry the
#' ## meta map through to the next process.
#' grep("emit:", lines, value = TRUE)
#'
#' ## The tag identifies the unit of work, not the process.
#' grep("tag ", lines, value = TRUE)
#'
#' ## Pipelines that do not use meta maps can opt out.
#' plain <- strsplit(nextflowModule(job, meta = FALSE), "\n", fixed = TRUE)[[1]]
#' grep("tag |path matrix", plain, value = TRUE)
#'
#' ## Written straight into a pipeline's modules/ directory.
#' path <- file.path(tempdir(), "toy_normalize.nf")
#' nextflowModule(job, file = path)
#' basename(path)
#' @export
nextflowModule <- function(job, image = NULL, file = NULL,
                           meta = TRUE) {
    if (is.character(job))
        job <- readJob(job)
    stopifnot(inherits(job, "BiocJob"))
    image <- image %||% job$container %||% .defaultContainer()
    proc <- .nextflowProcessName(job)
    out_file <- function(e) .defaultFileName(e$name, e$format)
    ## Inputs are staged under a fixed <option>.<format> name rather than
    ## their original file name.
    nf_path <- function(e, sep)
        sprintf("path%s%s, name: '%s'", sep, .nfVar(e$name), out_file(e))

    comment_for <- function(e, kind) {
        note <- if (identical(kind, "option")) {
            extras <- c(
                if (identical(e$type, "choice"))
                    paste0("one of: ", paste(as.character(e$choices),
                                             collapse = ", "))
                else e$type,
                if (!is.null(e$default))
                    paste0("default in spec: ",
                           if (is.logical(e$default))
                               tolower(as.character(e$default))
                           else e$default),
                if (isTRUE(e$required)) "required")
            paste(extras, collapse = "; ")
        } else {
            e$format
        }
        sprintf("// %s (%s)", .oneline(e$label %||% e$name), note)
    }

    if (meta) {
        in_comments <- c(
            "// meta: map identifying the unit of work; meta.id names the tag",
            vapply(job$inputs, function(e)
                sprintf("// %s: %s (%s)", .nfVar(e$name),
                        .oneline(e$label %||% e$name), e$format), ""))
        tuple_parts <- c("val(meta)",
                         vapply(job$inputs, function(e)
                             sprintf("path(%s, name: '%s')", .nfVar(e$name),
                                     out_file(e)), ""))
        inputs <- c(in_comments,
                    paste0("tuple ", paste(tuple_parts, collapse = ", ")))
        outputs <- vapply(job$outputs, function(e)
            sprintf("tuple val(meta), path('%s'), emit: %s",
                    out_file(e), e$name), "")
    } else {
        inputs <- unlist(lapply(job$inputs, function(e)
            c(comment_for(e, "input"), nf_path(e, " "))))
        outputs <- vapply(job$outputs, function(e)
            sprintf("path '%s', emit: %s", out_file(e), e$name), "")
    }
    options <- unlist(lapply(job$options, function(o)
        c(comment_for(o, "option"), sprintf("val %s", .nfVar(o$name)))))

    ## Values are quoted with embedded single quotes escaped, so a path
    ## or option value containing a quote cannot break the shell.
    script <- c(
        sprintf("Rscript -e '%s' \\\\", .execExpr(job)),
        vapply(job$inputs, function(e)
            sprintf("    --%s %s \\\\", e$name, .nfSquote(.nfVar(e$name))), ""),
        vapply(job$options, function(o)
            sprintf("    --%s %s \\\\", o$name, .nfSquote(.nfVar(o$name))), ""),
        vapply(job$outputs, function(e)
            sprintf("    --%s '%s' \\\\", e$name, out_file(e)), "")
    )
    script[length(script)] <- sub(" \\\\\\\\$", "", script[length(script)])

    tag <- if (meta) {
        "${meta.id}"
    } else if (length(job$inputs)) {
        sprintf("${%s.name}", .nfVar(job$inputs[[1L]]$name))
    } else {
        job$name
    }
    directives <- c(
        sprintf("tag \"%s\"", tag),
        sprintf("container '%s'", image),
        if (!is.null(job$resources$cpus))
            sprintf("cpus %d", as.integer(job$resources$cpus)),
        if (!is.null(job$resources$memory_gb))
            sprintf("memory '%s GB'", job$resources$memory_gb),
        if (!is.null(job$resources$disk_gb))
            sprintf("disk '%s GB'", job$resources$disk_gb)
    )

    indent <- function(lines, n)
        if (length(lines)) paste0(strrep(" ", n), lines) else character()

    text <- paste(c(
        sprintf("// Generated by BiocJobs %s from the '%s' job declared in",
                .biocjobsVersion(), job$name),
        sprintf("// Bioconductor package %s (inst/biocjobs/). Do not edit;",
                job$package),
        sprintf(paste0("// regenerate with: Rscript -e ",
                       "'BiocJobs::biocjobsCLI()' nextflow <pkg> %s"),
                job$name),
        "",
        sprintf("process %s {", proc),
        indent(directives, 4),
        "",
        "    input:",
        indent(inputs, 4),
        indent(options, 4),
        "",
        "    output:",
        indent(outputs, 4),
        "",
        "    script:",
        "    \"\"\"",
        indent(script, 4),
        "    \"\"\"",
        "",
        "    stub:",
        "    \"\"\"",
        indent(vapply(job$outputs, function(e)
            sprintf("touch '%s'", out_file(e)), ""), 4),
        "    \"\"\"",
        "}"
    ), collapse = "\n")

    if (is.null(file))
        return(text)
    writeLines(text, file)
    invisible(text)
}

## meta.yml parameter types (the registry schema's vocabulary) for each
## option type. A choice is a string restricted by `enum`.
.NF_META_TYPES <- c(string = "string", integer = "integer", float = "float",
                    boolean = "boolean", choice = "string")

## One meta.yml entry: label and help joined, as the registry shows them.
.nfMetaParam <- function(name, type, e, pattern = NULL) {
    desc <- .oneline(paste(c(e$label %||% e$name, e$help), collapse = ". "))
    c(list(name = name, type = type, description = desc),
      if (!is.null(pattern)) list(pattern = pattern),
      if (identical(e$type, "choice"))
          list(enum = as.list(as.character(e$choices))))
}

## The first citation DOI in the bare `10.x/...` form the registry
## schema requires, without a `https://doi.org/` or `doi:` prefix.
.nfDoi <- function(job) {
    doi <- Find(Negate(is.null), lapply(job$citations, `[[`, "doi"))
    if (!is.null(doi))
        sub("^(https?://(dx\\.)?doi\\.org/|doi:)", "", as.character(doi),
            ignore.case = TRUE)
}

## The meta.yml of a module directory, as a list in the shape of the
## Nextflow module schema
## (https://github.com/nextflow-io/schemas, module/v1). Inputs and
## outputs follow the process signature: the meta-led tuple is a nested
## list, each option one entry.
.nextflowMeta <- function(job, namespace, meta) {
    out_file <- function(e) .defaultFileName(e$name, e$format)
    meta_param <- list(
        name = "meta", type = "map",
        description = "Metadata map; meta.id identifies the unit of work")
    files_in <- lapply(job$inputs, function(e)
        .nfMetaParam(.nfVar(e$name), "file", e))
    options <- lapply(job$options, function(o)
        .nfMetaParam(.nfVar(o$name), .NF_META_TYPES[[o$type]], o))
    outputs <- lapply(job$outputs, function(e) {
        p <- .nfMetaParam(e$name, "file", e, pattern = out_file(e))
        if (meta) list(meta_param, p) else p
    })
    homepage <- sprintf("https://bioconductor.org/packages/%s", job$package)
    tool <- c(list(description = .oneline(job$title %||% job$package),
                   homepage = homepage),
              if (!is.null(doi <- .nfDoi(job))) list(doi = doi))
    list(
        name = paste0(namespace, "/", job$name),
        version = as.character(job$version %||% "0.1.0"),
        description = .oneline(job$description %||% job$title %||% job$name),
        keywords = list("bioconductor", tolower(job$package)),
        license = job$license %||% "MIT",
        tools = list(structure(list(tool), names = job$package)),
        input = c(if (meta) list(c(list(meta_param), files_in))
                  else files_in,
                  options),
        output = outputs
    )
}

## README.md of a module directory: what the job does and how to call it.
.nextflowReadme <- function(job, namespace, image, meta) {
    proc <- .nextflowProcessName(job)
    ref <- paste0(namespace, "/", job$name)
    args <- c(if (meta)
                  sprintf("[ [id: 'sample1'], %s ]",
                          paste(vapply(job$inputs, function(e)
                              sprintf("file(params.%s)", e$name), ""),
                              collapse = ", "))
              else vapply(job$inputs, function(e)
                  sprintf("file(params.%s)", e$name), ""),
              vapply(job$options, function(o)
                  sprintf("params.%s", o$name), ""))
    paste(c(
        sprintf("# %s", ref),
        "",
        sprintf(paste0("Generated by BiocJobs %s from the `%s` job of the ",
                       "Bioconductor package [%s](https://bioconductor.org/",
                       "packages/%s). Do not edit; regenerate it from the ",
                       "job specification."),
                .biocjobsVersion(), job$name, job$package, job$package),
        "",
        "## Summary",
        "",
        .oneline(job$description %||% job$title %||% job$name),
        "",
        "## Get started",
        "",
        "```nextflow",
        sprintf("include { %s } from '%s'", proc, ref),
        "",
        "workflow {",
        sprintf("    %s(", proc),
        paste0("        ", args,
               c(rep(",", max(length(args) - 1L, 0L)), "")),
        "    )",
        "}",
        "```",
        "",
        paste0("Inputs are positional: the files, then every option in the ",
               "order `meta.yml` lists them."),
        "",
        "## Dependencies",
        "",
        sprintf("Runs in the container `%s`.", image),
        "",
        "## License",
        "",
        job$license %||% "MIT"
    ), collapse = "\n")
}

## Signal that the Nextflow module registry would refuse a module: a
## classed error, so callers such as biocjobsCLI() can tell it apart from
## other failures.
.registryRefusal <- function(...)
    stop(structure(class = c("biocjobs_registry_refusal", "error",
                             "condition"),
                   list(message = paste0(...), call = NULL)))

#' Write a Nextflow module directory from a job
#'
#' Writes the module layout that `nextflow module create` produces and the
#' Nextflow module registry accepts: `main.nf` (from [nextflowModule()]),
#' a `meta.yml` describing the module, its inputs and its outputs, and a
#' `README.md`. Check the result with `nextflow module validate <dir>`.
#'
#' It also writes an [nf-test](https://www.nf-test.com) file,
#' `tests/main.nf.test`, with the files the job's tests reference staged
#' in `tests/data/`. Each test case in the specification becomes a test
#' that runs the job in its container and compares the outputs the way
#' the Galaxy tests do; a further `-stub` test checks the module's wiring
#' without R or a container. Run them with
#' `nf-test test <dir>/tests/main.nf.test`. A test case is left out, with
#' a warning, when it lacks a single value for every input and option, or
#' uses a file that cannot be staged or whose name another test file
#' shares in `tests/data/`.
#'
#' The module is named `<namespace>/<job name>`. Its version, description
#' and license come from the job specification.
#'
#' @inheritParams nextflowModule
#' @param dir Directory to write the module into; created if missing.
#' @param namespace Registry namespace the module is named under.
#' @return `dir`, invisibly.
#' @examples
#' toy <- system.file("examples", "toy", package = "BiocJobs")
#' job <- readJob(file.path(toy, "inst", "biocjobs", "toy-normalize.yaml"))
#'
#' dir <- file.path(tempdir(), "modules", "biocjobs", "toy-normalize")
#' writeNextflowModule(job, dir)
#' list.files(dir)
#' cat(head(readLines(file.path(dir, "meta.yml")), 12), sep = "\n")
#' @export
writeNextflowModule <- function(job, dir, image = NULL, meta = TRUE,
                                namespace = "biocjobs") {
    if (is.character(job))
        job <- readJob(job)
    stopifnot(inherits(job, "BiocJob"))
    ## The registry schema (nextflow-io/schemas, module/v1) is stricter
    ## than validateJob(): reject what `nextflow module validate` would.
    if (!grepl("^[a-zA-Z0-9_-]+$", job$name))
        .registryRefusal("job '", job$name, "': a Nextflow module name allows only ",
             "letters, digits, '_' and '-' (no '.')")
    if (!grepl("^[a-zA-Z0-9._-]+$", namespace))
        .registryRefusal("namespace '", namespace, "': a Nextflow module namespace ",
             "allows only letters, digits, '.', '_' and '-'")
    doi <- .nfDoi(job)
    if (!is.null(doi) && !grepl("^10\\.[0-9]{4,9}/[^,]+$", doi))
        .registryRefusal("job '", job$name, "': citation DOI '", doi, "' is not of ",
             "the form '10.NNNN/suffix'")
    version <- as.character(job$version %||% "0.1.0")
    if (!grepl("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9_.-]+)?$", version))
        .registryRefusal("job '", job$name, "': version '", version, "' is not ",
             "semantic (MAJOR.MINOR.PATCH, e.g. '1.0.0'); quote it in the ",
             "YAML so it is not read as a number")
    image <- image %||% job$container %||% .defaultContainer()
    nf_test <- .nextflowTest(job, meta)
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    nextflowModule(job, image = image, meta = meta,
                   file = file.path(dir, "main.nf"))
    header <- sprintf(paste0("# Generated by BiocJobs %s from the '%s' job ",
                             "of Bioconductor package %s. Do not edit."),
                      .biocjobsVersion(), job$name, job$package)
    cat(header, "\n",
        yaml::as.yaml(.nextflowMeta(job, namespace, meta),
                      indent.mapping.sequence = TRUE),
        file = file.path(dir, "meta.yml"), sep = "")
    writeLines(.nextflowReadme(job, namespace, image, meta),
               file.path(dir, "README.md"))
    tests <- file.path(dir, "tests")
    dir.create(tests, showWarnings = FALSE)
    writeLines(nf_test, file.path(tests, "main.nf.test"))
    .stageTestFiles(job, file.path(tests, "data"))
    invisible(dir)
}

## A value as a Groovy single-quoted string literal. With `gstring`, the
## literal is written inside the triple-quoted `process { """...""" }`
## block of an nf-test file; that block is itself a Groovy string, so its
## backslashes and `$` are escaped once more on top of the literal's own.
## Plain Groovy code, such as the `then { }` block, takes `gstring = FALSE`.
.nfTestLiteral <- function(value, gstring = TRUE) {
    lit <- gsub("'", "\\'", gsub("\\", "\\\\", as.character(value),
                                 fixed = TRUE), fixed = TRUE)
    ## Escaping `"` keeps a `"""` in the value from closing the block.
    lit <- gsub("\"", "\\\"", lit, fixed = TRUE)
    lit <- gsub("\r", "\\r", gsub("\n", "\\n", lit, fixed = TRUE),
                fixed = TRUE)
    if (gstring)
        lit <- gsub("$", "\\$", gsub("\\", "\\\\", lit, fixed = TRUE),
                    fixed = TRUE)
    paste0("'", lit, "'")
}

## `"${moduleTestDir}/data/<basename>"` for a test file, its basename
## escaped for that double-quoted GString and, with `gstring`, once more for
## the process block around it.
.nfTestDataFile <- function(path, gstring = TRUE) {
    name <- gsub('([\\\\"$])', "\\\\\\1", basename(path))
    if (gstring)
        name <- gsub('([\\\\$])', "\\\\\\1", name)
    sprintf("\"${moduleTestDir}/data/%s\"", name)
}

## Whether a value can go into an nf-test file as a bare Groovy number:
## plain decimals only, so nothing else lands there as Groovy code. No
## leading zero: Groovy reads 010 as octal 8, and 08 does not compile.
.nfIsNumber <- function(value)
    length(value) == 1L &&
        grepl("^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][-+]?[0-9]+)?$",
              as.character(value))

## Groovy source for an option value passed to the process: booleans and
## numbers as literals, everything else as a string.
.nfTestValue <- function(value, option) {
    if (is.logical(value) && !is.na(value))
        return(tolower(as.character(value)))
    if (option$type %in% c("integer", "float") && .nfIsNumber(value))
        return(as.character(value))
    .nfTestLiteral(value)
}

## Assertions on one output of a test case, mirroring the Galaxy
## comparisons: sim_size (size within `delta` bytes, Galaxy's default
## 10000), diff (identical content), has_text, or a non-empty file.
.nfTestOutputAsserts <- function(e, spec, meta) {
    out <- sprintf("process.out.%s[0]%s", e$name, if (meta) "[1]" else "")
    got <- sprintf("new File(%s)", out)
    expected <- if (!is.null(spec$file))
        sprintf("new File(%s)", .nfTestDataFile(spec$file, gstring = FALSE))
    compare <- spec$compare %||% "sim_size"
    if (is.null(expected)) {
        if (!is.null(spec$has_text))
            sprintf("assert %s.text.contains(%s)", got,
                    .nfTestLiteral(spec$has_text, gstring = FALSE))
        else sprintf("assert %s.length() > 0", got)
    } else if (identical(compare, "diff")) {
        sprintf("assert %s.text == %s.text", got, expected)
    } else {
        ## Other Galaxy comparisons have no direct equivalent; fall back to
        ## the size check, which the expected file still supports.
        delta <- spec$delta %||% 10000
        if (!.nfIsNumber(delta)) {
            warning("output '", e$name, "': delta '", paste(delta),
                    "' is not a number; using 10000", call. = FALSE)
            delta <- 10000
        }
        sprintf("assert Math.abs(%s.length() - %s.length()) <= %s",
                got, expected, as.character(delta))
    }
}

## The `process { """...""" }` input lines for a test case. The test
## file itself stands in for any input `tc` leaves out, and an option's
## name for any option without a value. Only the stub test gets there
## (.nextflowTest() skips real cases that leave values out): the stub block
## never reads them, but Nextflow needs a file that exists to stage.
.nfTestInputs <- function(job, tc, meta) {
    file_for <- function(e) {
        v <- tc$inputs[[e$name]]
        if (length(v) == 1L) sprintf("file(%s)", .nfTestDataFile(v))
        else "file(\"${moduleTestDir}/main.nf.test\")"
    }
    files <- vapply(job$inputs, file_for, "")
    first <- if (meta)
        sprintf("[ [id: 'test'], %s ]", paste(files, collapse = ", "))
    else files
    opts <- vapply(job$options, function(o) {
        v <- tc$options[[o$name]] %||% o$default
        if (length(v) == 1L) .nfTestValue(v, o) else .nfTestLiteral(o$name)
    }, "")
    args <- c(first, opts)
    sprintf("input[%d] = %s", seq_along(args) - 1L, args)
}

## An nf-test file for a module: one test per spec test case, run in the
## job's container, plus a stub test that needs neither R nor a container.
.nextflowTest <- function(job, meta) {
    proc <- .nextflowProcessName(job)
    block <- function(name, inputs, asserts, stub = FALSE) {
        c(sprintf("    test(%s) {", .nfTestLiteral(name, gstring = FALSE)),
          if (stub) c("", "        tag \"stub\"", "        options \"-stub\""),
          "",
          "        when {",
          "            process {",
          "                \"\"\"",
          paste0("                ", inputs),
          "                \"\"\"",
          "            }",
          "        }",
          "",
          "        then {",
          "            assert process.success",
          paste0("            ", asserts),
          "        }",
          "    }")
    }
    ## Where each case's files are, NA for one that cannot be staged.
    sources <- lapply(job$tests, function(tc) {
        f <- .testCaseFiles(tc)
        stats::setNames(vapply(f, function(x)
            .testFileSource(job, x, warn = FALSE) %||% NA_character_, ""), f)
    })
    ## Test files are staged flat into tests/data/, so two different files
    ## with one basename leave only one of them there.
    staged <- as.character(unlist(sources, use.names = FALSE))
    staged <- unique(staged[!is.na(staged)])
    clash <- unique(basename(staged)[duplicated(basename(staged))])
    cases <- lapply(seq_along(job$tests), function(i) {
        tc <- job$tests[[i]]
        ## main.nf takes one value for every input and option, so a case
        ## that leaves one out, or gives several, cannot run as an nf-test;
        ## the stub test still covers the job.
        names_of <- function(x) vapply(x, `[[`, "", "name")
        left_out <- c(
            names_of(Filter(function(e) length(tc$inputs[[e$name]]) != 1L,
                            job$inputs)),
            names_of(Filter(function(o)
                length(tc$options[[o$name]] %||% o$default) != 1L,
                job$options)))
        if (length(left_out)) {
            warning("job '", job$name, "': test ", i, " gives no single ",
                    "value for ", paste0("'", left_out, "'", collapse = ", "),
                    ", which the Nextflow module needs; skipping it in the ",
                    "nf-test", call. = FALSE)
            return(NULL)
        }
        skip <- function(why, what) {
            warning("job '", job$name, "': test ", i, " uses ", why, " (",
                    paste0("'", what, "'", collapse = ", "), "); skipping ",
                    "it in the nf-test", call. = FALSE)
            NULL
        }
        src <- sources[[i]]
        if (anyNA(src))
            return(skip("a file that cannot be staged",
                        names(src)[is.na(src)]))
        shared <- intersect(basename(src), clash)
        if (length(shared))
            return(skip(paste("a file whose name another test file shares,",
                              "which tests/data/ cannot hold apart"),
                        shared))
        asserts <- unlist(lapply(job$outputs, function(e) {
            o <- tc$outputs[[e$name]]
            .nfTestOutputAsserts(e, if (is.list(o)) o else list(), meta)
        }))
        block(sprintf("%s - test %d", job$name, i),
              .nfTestInputs(job, tc, meta), asserts)
    })
    stub_asserts <- vapply(job$outputs, function(e)
        sprintf("assert process.out.%s.size() == 1", e$name), "")
    stub_inputs <- .nfTestInputs(job, if (length(job$tests)) job$tests[[1L]],
                                 meta)
    paste(c(
        sprintf("// Generated by BiocJobs %s from the '%s' job. Do not edit.",
                .biocjobsVersion(), job$name),
        "",
        "nextflow_process {",
        "",
        sprintf("    name \"Test %s\"", proc),
        "    script \"../main.nf\"",
        sprintf("    process \"%s\"", proc),
        "",
        unlist(lapply(Filter(length, cases), function(x) c(x, ""))),
        block(sprintf("%s - stub", job$name), stub_inputs, stub_asserts,
              stub = TRUE),
        "}"
    ), collapse = "\n")
}
