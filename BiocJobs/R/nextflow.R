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
    invisible(dir)
}
