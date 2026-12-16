## Path helpers for the shipped toy example package.

toy_pkg <- function() {
    path <- system.file("examples", "toy", package = "BiocJobs")
    stopifnot(nzchar(path))
    path
}

toy_yaml <- function() {
    file.path(toy_pkg(), "inst", "biocjobs", "toy-normalize.yaml")
}

toy_job <- function() {
    readJob(toy_yaml())
}

## A small numeric matrix on disk, returned as a path.
toy_matrix_file <- function(dir = tempfile("toydata_")) {
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    path <- file.path(dir, "matrix.tsv")
    m <- matrix(1:12, nrow = 4,
                dimnames = list(paste0("g", 1:4), paste0("s", 1:3)))
    write.table(data.frame(id = rownames(m), m),
                path, sep = "\t", quote = FALSE, row.names = FALSE)
    path
}

## The toy spec as a plain list, for tests that modify it.
toy_spec_list <- function() {
    unclass(toy_job())
}

as_job <- function(x) {
    class(x) <- "BiocJob"
    x
}

## The toy spec plus three options declared `required: false` without a
## default, in a temporary copy of the toy package so the installed one is
## left untouched and relative paths still resolve.
toy_optional_yaml <- function() {
    dir <- tempfile("toy_optional_")
    dir.create(dir)
    file.copy(toy_pkg(), dir, recursive = TRUE)
    path <- file.path(dir, "toy", "inst", "biocjobs", "toy-normalize.yaml")
    spec <- yaml::read_yaml(path)
    spec$options <- c(spec$options, list(
        list(name = "tag", type = "string", required = FALSE, label = "Tag"),
        list(name = "top_n", type = "integer", required = FALSE,
             label = "Top N"),
        list(name = "flag", type = "boolean", required = FALSE,
             label = "Flag")))
    yaml::write_yaml(spec, path)
    path
}
