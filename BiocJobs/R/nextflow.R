## Nextflow target.
##
## A job maps onto a DSL2 process in its own module file: declared file
## inputs and options become a single nf-core style
## `tuple val(meta), path(...), val(...)` input, outputs are emitted under
## stable names carrying `meta` through, and resources map to process directives.  The
## script block runs the same self-locating
## `Rscript -e 'BiocJobs::execJob(...)'` command used by every other target,
## and a stub block makes the module testable with `nextflow run -stub` in
## environments without R.

## writeNextflowModule() admits only names that start with a letter, so the
## result is a legal process name.
.nextflowProcessName <- function(job)
    toupper(gsub("[^A-Za-z0-9_]", "_", as.character(job$name)))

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

## The main.nf of a module directory: one process whose file inputs and
## options travel in one tuple input, so each element of a channel carries
## everything one run needs. A `stub` block lets pipelines smoke-test with
## `-stub-run`. With `meta` (the nf-core convention) the tuple is led by
## `val(meta)`, every output is emitted as `tuple val(meta), path(...)`, and
## the tag is `${meta.id}`; without it, the tag is the first input file's
## name.
.nextflowModule <- function(job, image = NULL, meta = TRUE) {
    if (is.character(job))
        job <- readJob(job)
    stopifnot(inherits(job, "BiocJob"))
    image <- image %||% job$container %||% .defaultContainer()
    proc <- .nextflowProcessName(job)
    out_file <- function(e) .defaultFileName(e$name, e$format)
    ## Original names under inputs/: an output cannot overwrite an input
    ## through its staging symlink, and an index file stays beside the file
    ## it indexes.
    in_path <- function(e) sprintf("%s, stageAs: 'inputs/*'", .nfVar(e$name))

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
                if (isTRUE(e$required)) "required"
                else if (.optionalNoDefault(e))
                    "optional; null, [] or '' leaves it unset")
            paste(extras, collapse = "; ")
        } else {
            paste(c(e$format, if (isFALSE(e$required))
                "optional; [] leaves it out"), collapse = "; ")
        }
        sprintf("// %s: %s (%s)", .nfVar(e$name),
                .oneline(e$label %||% e$name), note)
    }

    ## One tuple input: the meta map (when used), the files, then the
    ## options, each element annotated on its own comment line.
    parts <- c(if (meta) "val(meta)",
               vapply(job$inputs, function(e)
                   sprintf("path(%s)", in_path(e)), ""),
               vapply(job$options, function(o)
                   sprintf("val(%s)", .nfVar(o$name)), ""))
    inputs <- c(
        if (meta)
            "// meta: map identifying the unit of work; meta.id names the tag",
        vapply(job$inputs, comment_for, "", kind = "input"),
        vapply(job$options, comment_for, "", kind = "option"),
        if (length(parts) > 1L)
            paste0("tuple ", paste(parts, collapse = ", "))
        else sub("^(\\w+)\\((.*)\\)$", "\\1 \\2", parts))
    outputs <- vapply(job$outputs, function(e)
        sprintf(if (meta) "tuple val(meta), path('%s'), emit: %s"
                else "path '%s', emit: %s", out_file(e), e$name), "")

    ## Nextflow shell-escapes a path interpolated into the script, so file
    ## inputs are left unquoted. Its escaping leaves `{ } * ? [` alone, so
    ## file names containing them are not supported (brace and glob
    ## expansion).
    ## Option values are single-quoted so spaces and shell metacharacters
    ## such as `~` in a design formula reach the script intact; an option
    ## value containing a single quote is not supported.
    ## null, [] or '' leaves an optional option unset: its whole flag is
    ## decided before the shell string, which then only references the
    ## result. The leading `_` keeps the variable apart from every input
    ## and option, whose names start with a letter.
    ## An optional file input passed as [] renders empty, which would leave
    ## its flag without a value, so its flag is decided the same way.
    opt_args <- c(
        unlist(lapply(job$inputs, function(e)
            if (isFALSE(e$required))
                sprintf("def _args_%s = %s ? \"--%s ${%s}\" : ''",
                        .nfVar(e$name), .nfVar(e$name), e$name,
                        .nfVar(e$name)))),
        unlist(lapply(job$options, function(o)
            if (.optionalNoDefault(o))
                sprintf("def _args_%s = %s in [null, '', []] ? '' : \"--%s '${%s}'\"",
                        .nfVar(o$name), .nfVar(o$name), o$name,
                        .nfVar(o$name)))))
    script <- c(
        sprintf("Rscript -e '%s' \\\\", .execExpr(job)),
        vapply(job$inputs, function(e)
            if (isFALSE(e$required))
                sprintf("    ${_args_%s} \\\\", .nfVar(e$name))
            else
                sprintf("    --%s ${%s} \\\\", e$name, .nfVar(e$name)), ""),
        vapply(job$options, function(o)
            if (.optionalNoDefault(o))
                sprintf("    ${_args_%s} \\\\", .nfVar(o$name))
            else
                sprintf("    --%s '${%s}' \\\\", o$name, .nfVar(o$name)), ""),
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
                       "'BiocJobs::biocjobsCLI()' nextflow <pkg> %s ",
                       "--out <dir>"),
                job$name),
        "",
        sprintf("process %s {", proc),
        indent(directives, 4),
        "",
        ## A job without inputs or options (meta = FALSE) has no input
        ## block: an empty one does not parse.
        if (length(parts)) c("    input:", indent(inputs, 4), ""),
        "    output:",
        indent(outputs, 4),
        "",
        "    script:",
        indent(opt_args, 4),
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
## outputs follow the process signature: the one input tuple (meta, files,
## options) is a nested list.
.nextflowMeta <- function(job, namespace, meta) {
    out_file <- function(e) .defaultFileName(e$name, e$format)
    meta_param <- list(
        name = "meta", type = "map",
        description = "Metadata map; meta.id identifies the unit of work")
    tuple_in <- c(if (meta) list(meta_param),
                  lapply(job$inputs, function(e)
                      .nfMetaParam(.nfVar(e$name), "file", e)),
                  lapply(job$options, function(o)
                      .nfMetaParam(.nfVar(o$name), .NF_META_TYPES[[o$type]],
                                   o)))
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
        input = if (length(tuple_in) > 1L) list(tuple_in) else tuple_in,
        output = outputs
    )
}

## An option's value for the README example: its spec default as a Groovy
## literal, null when it may be left unset, else a params reference to set.
.nfLiteral <- function(o) {
    d <- o$default
    if (is.null(d))
        return(if (.optionalNoDefault(o)) "null"
               else sprintf("params.%s", o$name))
    if (is.logical(d)) tolower(as.character(d))
    else if (is.numeric(d)) as.character(d)
    else sprintf("'%s'", gsub("'", "\\\\'", d))
}

## README.md of a module directory: what the job does and how to call it.
.nextflowReadme <- function(job, namespace, image, meta) {
    proc <- .nextflowProcessName(job)
    ref <- paste0(namespace, "/", job$name)
    elems <- c(if (meta) "[id: 'sample1']",
               vapply(job$inputs, function(e)
                   sprintf("file(params.%s)", e$name), ""),
               vapply(job$options, .nfLiteral, ""))
    args <- if (length(elems) > 1L)
        c("[", paste0("    ", elems, c(rep(",", length(elems) - 1L), "")), "]")
    else elems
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
        paste0("        ", args),
        "    )",
        "}",
        "```",
        "",
        paste0("The input is one tuple, its elements positional: ",
               if (meta) "the meta map, ",
               "the files, then every option, in the order `meta.yml` ",
               "lists them.",
               if (any(vapply(job$inputs, function(e) isFALSE(e$required),
                              NA)))
                   " Pass `[]` for an optional file input to leave it out.",
               if (length(job$options))
                   paste0(" Options show their spec defaults; give each a ",
                          "value, as `null` leaves unset only an option ",
                          "without a default.")),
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

#' Write a Nextflow module directory from a job
#'
#' Writes the module layout that `nextflow module create` produces and the
#' Nextflow module registry accepts: `main.nf` with one DSL2 process, a
#' `meta.yml` describing the module, its inputs and its outputs, and a
#' `README.md`. Check the result with `nextflow module validate <dir>`.
#'
#' The process runs the job's script with the same
#' `Rscript -e 'BiocJobs::execJob(...)'` command as every other target.
#' The job's file inputs and options travel together in one
#' `tuple path(...), val(...)` input, so each channel element carries
#' everything one run needs, and a `stub` block lets pipelines be
#' smoke-tested with `-stub-run`. By default the module follows the
#' nf-core convention: that tuple is led by a `meta` map, every output is
#' emitted as `tuple val(meta), path(...)` so that map flows on to the next
#' process, and the process `tag` is `${meta.id}`. Input files are staged
#' under `inputs/` in the task work directory with their original names, so
#' an output cannot overwrite an input and an index file stays next to the
#' file it indexes, but two file inputs with the same name collide there.
#' File paths are passed as Nextflow shell-escapes them, which leaves
#' `{ } * ? [` alone, so file names containing them are not supported.
#' Option values are passed in single quotes, so an option value must not
#' contain one; pass `null`, `[]` or `''` to leave an
#' option declared `required: false` without a default unset, and `[]` to
#' leave out a file input declared `required: false`.
#'
#' It also writes an [nf-test](https://www.nf-test.com) file,
#' `tests/main.nf.test`, with the files the job's tests reference staged
#' in `tests/data/`. Each test case in the specification becomes a test
#' that runs the job in its container and compares the outputs the way
#' the Galaxy tests do; a further `-stub` test checks the module's wiring
#' without running the job's script. Run them with
#' `nf-test test <dir>/tests/main.nf.test`. A test case is left out, with
#' a warning, when it lacks a single value for every input and option, or
#' uses a file that cannot be staged or whose name another test file
#' shares in `tests/data/`.
#'
#' The module is named `<namespace>/<job name>`. Its version, description
#' and license come from the job specification. A job whose name does not
#' start with a lowercase letter or contains `.`, whose version is not
#' `MAJOR.MINOR.PATCH`, optionally with a `-prerelease` suffix, or whose
#' citation DOI is not of the form `10.NNNN/suffix` is refused with an
#' error before any file is written, as the registry or a pipeline
#' including the module would refuse it. So is a `dir` that names an
#' existing file.
#'
#' @param job A `BiocJob` object, or path to a job YAML file.
#' @param image Container image; defaults to the job's `container` field,
#'   then to the current Bioconductor docker image.
#' @param meta Emit nf-core style `meta` maps (default `TRUE`). Pass
#'   `FALSE` for a tuple without `meta`, plain `path` outputs and a tag from
#'   the first input file's name, for pipelines without meta maps.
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
#'
#' ## The process: resource directives and container come from the
#' ## specification, file inputs (`path`) and options (`val`) form one
#' ## tuple, and outputs are emitted under their declared names with the
#' ## meta map.
#' nf <- readLines(file.path(dir, "main.nf"))
#' grep("process |container |tag |tuple|emit:", nf, value = TRUE)
#' @export
writeNextflowModule <- function(job, dir, image = NULL, meta = TRUE,
                                namespace = "biocjobs") {
    if (is.character(job))
        job <- readJob(job)
    stopifnot(inherits(job, "BiocJob"))
    ## The registry schema (nextflow-io/schemas, module/v1) and the
    ## `include { X } from '<namespace>/<name>'` reference are stricter than
    ## validateJob(): reject what `nextflow module validate` or a pipeline
    ## including the module would.
    if (!grepl("^[a-z][a-z0-9_-]*$", job$name))
        stop("job '", job$name, "': a Nextflow module name must start with ",
             "a lowercase letter and contain only lowercase letters, ",
             "digits, '_' and '-'", call. = FALSE)
    if (!grepl("^[a-z0-9][a-z0-9._-]*$", namespace))
        stop("namespace '", namespace, "': a Nextflow module namespace must ",
             "start with a lowercase letter or digit and contain only ",
             "lowercase letters, digits, '.', '_' and '-'", call. = FALSE)
    doi <- .nfDoi(job)
    if (!is.null(doi) && !grepl("^10\\.[0-9]{4,9}/[^,]+$", doi))
        stop("job '", job$name, "': citation DOI '", doi, "' is not of ",
             "the form '10.NNNN/suffix'", call. = FALSE)
    version <- as.character(job$version %||% "0.1.0")
    if (!grepl("^[0-9]+\\.[0-9]+\\.[0-9]+(-[A-Za-z0-9_.-]+)?$", version))
        stop("job '", job$name, "': version '", version, "' is not ",
             "semantic (MAJOR.MINOR.PATCH with an optional -prerelease ",
             "suffix, e.g. '1.0.0' or '1.0.0-rc.1'); quote it in the YAML so ",
             "it is not read as a number", call. = FALSE)
    image <- image %||% job$container %||% .defaultContainer()
    if (file.exists(dir) && !dir.exists(dir))
        stop("'", dir, "' is a file; a Nextflow module is written to a ",
             "directory", call. = FALSE)
    nf_test <- .nextflowTest(job, meta)
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    writeLines(.nextflowModule(job, image = image, meta = meta),
               file.path(dir, "main.nf"))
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
        ## [] is how the module leaves out an optional file input.
        if (length(v) == 1L) sprintf("file(%s)", .nfTestDataFile(v))
        else if (is.null(v) && isFALSE(e$required)) "[]"
        else "file(\"${moduleTestDir}/main.nf.test\")"
    }
    opts <- vapply(job$options, function(o) {
        v <- tc$options[[o$name]] %||% o$default
        ## '' is how the module leaves an optional option unset.
        if (length(v) == 1L) .nfTestValue(v, o)
        else if (is.null(v) && .optionalNoDefault(o)) "''"
        else .nfTestLiteral(o$name)
    }, "")
    ## The module takes one input: a tuple, or the lone element itself.
    parts <- c(if (meta) "[id: 'test']",
               vapply(job$inputs, file_for, ""), opts)
    sprintf("input[0] = %s", if (length(parts) > 1L)
        sprintf("[ %s ]", paste(parts, collapse = ", ")) else parts)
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
        ## main.nf takes one value for every input and option (an optional
        ## file input, or an optional option without a default, may be left
        ## out), so a case that leaves one out, or gives several, cannot run
        ## as an nf-test; the stub test still covers the job.
        names_of <- function(x) vapply(x, `[[`, "", "name")
        left_out <- c(
            names_of(Filter(function(e) {
                v <- tc$inputs[[e$name]]
                length(v) != 1L && !(is.null(v) && isFALSE(e$required))
            }, job$inputs)),
            names_of(Filter(function(o) {
                v <- tc$options[[o$name]] %||% o$default
                length(v) != 1L && !(is.null(v) && .optionalNoDefault(o))
            }, job$options)))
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
