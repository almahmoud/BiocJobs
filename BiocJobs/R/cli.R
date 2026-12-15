## Command-line interface for automation.
##
## Everything the framework does is reachable from a shell, so build
## infrastructure needs nothing but:
##
##     Rscript -e 'BiocJobs::biocjobsCLI()' <command> <pkg> [job] [options]

.CLI_USAGE <- "
BiocJobs command line interface

usage:
  Rscript -e 'BiocJobs::biocjobsCLI()' <command> [arguments]

commands:
  list     <pkg>                       list jobs declared by a package
  validate <pkg>                       validate all job specs (exit 1 on error)
  manifest <pkg> [--out FILE]          write the package job manifest (JSON)
  tes      <pkg> <job> [--out FILE] [--image REF]
                                       generate a TES task template (JSON)
  galaxy   <pkg> <job> [--out FILE]    generate a Galaxy tool wrapper (XML)
  nextflow <pkg> <job> [--out FILE | --dir DIR]
                                       generate a Nextflow DSL2 module; --dir
                                       writes a registry module directory
  wdl      <pkg> <job> [--out FILE]    generate a WDL task
  htcondor <pkg> <job> [--out FILE]    generate an HTCondor submit file
  kubernetes <pkg> <job> [--out FILE] [--image REF] [--claim PVC]
                                       generate a Kubernetes Job (YAML)
  run      <pkg> <job> [--workdir DIR] [--<param> <value> ...]
                                       run a job locally

--image overrides the container declared in the specification; every
generator accepts it.

<pkg> is a package source directory, an installed package directory, or an
installed package name.
"

#' BiocJobs command line interface
#'
#' Entry point for shell-driven use; `biocjobsCLI("help")` prints the
#' command reference.  Exits the R session with a non-zero status on
#' failure when run non-interactively.
#'
#' @param args Command-line arguments; defaults to
#'   `commandArgs(trailingOnly = TRUE)`.
#' @return The exit status, invisibly, in an interactive session;
#'   otherwise quits R with that status: 0 on success, 3 when
#'   `nextflow --dir` stops because the Nextflow module registry would
#'   refuse the module (see [writeNextflowModule()]), 1 on any other
#'   failure.
#' @examples
#' ## The CLI exists for shells and build infrastructure; from R, call the
#' ## same functions it dispatches to.
#' toy <- system.file("examples", "toy", package = "BiocJobs")
#'
#' jobs <- findJobs(toy)                 # biocjobsCLI(c("list", toy))
#' names(jobs)
#'
#' issues <- validateJob(jobs[[1]])      # biocjobsCLI(c("validate", toy))
#' length(issues)                        # 0 => the CLI would exit 0
#'
#' ## biocjobsCLI(c("nextflow", toy, "toy-normalize", "--out", out))
#' out <- file.path(tempdir(), "toy_normalize.nf")
#' nextflowModule(jobs[[1]], file = out)
#' file.exists(out)
#' @export
biocjobsCLI <- function(args = commandArgs(trailingOnly = TRUE)) {
    status <- .cliRun(args)
    if (!interactive())
        quit(status = status, save = "no")
    invisible(status)
}

## Dispatch a command and turn an error into its exit status: 3 when the
## Nextflow module registry would refuse the module, 1 otherwise.
.cliRun <- function(args) {
    report <- function(e) message("error: ", conditionMessage(e))
    tryCatch(.cliDispatch(args),
             biocjobs_registry_refusal = function(e) { report(e); 3L },
             error = function(e) { report(e); 1L })
}

.cliDispatch <- function(args) {
    if (!length(args)) {
        message(.CLI_USAGE)
        return(1L)
    }
    command <- args[[1L]]
    rest <- args[-1L]

    if (command %in% c("help", "--help", "-h")) {
        message(.CLI_USAGE)
        return(0L)
    }
    if (!command %in% c("list", "validate", "manifest", "tes", "galaxy",
                        "nextflow", "wdl", "htcondor", "kubernetes", "run"))
        stop("unknown command '", command, "'")
    if (!length(rest))
        stop("command '", command, "' needs a package argument")

    pkg <- rest[[1L]]
    rest <- rest[-1L]

    switch(
        command,
        list = {
            jobs <- findJobs(pkg)
            if (!length(jobs)) {
                message("no jobs declared")
            } else {
                for (job in jobs) print(job)
            }
            0L
        },
        validate = {
            jobs <- findJobs(pkg, validate = FALSE)
            if (!length(jobs))
                message("no jobs declared")
            n_err <- 0L
            for (job in jobs) {
                issues <- validateJob(job)
                for (i in issues) {
                    message(job$name %||% "?", ": ", i$severity, ": ",
                            i$message)
                    if (identical(i$severity, "error"))
                        n_err <- n_err + 1L
                }
            }
            if (n_err) {
                message(n_err, " error(s)")
                1L
            } else {
                message("all job specifications valid")
                0L
            }
        },
        manifest = {
            opts <- .parseArgv(rest)
            out <- opts$out
            manifest <- jobManifest(pkg, file = out)
            if (is.null(out))
                cat(jsonlite::toJSON(unclass(manifest), auto_unbox = TRUE,
                                     pretty = TRUE), "\n")
            else message("wrote ", out)
            0L
        },
        tes = ,
        galaxy = ,
        nextflow = ,
        wdl = ,
        htcondor = ,
        kubernetes = {
            if (!length(rest))
                stop("command '", command, "' needs a job name")
            jobname <- rest[[1L]]
            opts <- .parseArgv(rest[-1L])
            kube <- identical(command, "kubernetes")
            nf <- identical(command, "nextflow")
            unknown <- setdiff(names(opts),
                               c("out", "image", if (kube) "claim",
                                 if (nf) "dir"))
            if (length(unknown))
                stop("'", command, "' does not accept ",
                     paste0("--", unknown, collapse = ", "),
                     if (kube)
                         "; fill inputs and options with kubernetesJob()")
            if (!is.null(opts$out) && !is.null(opts$dir))
                stop("give '", command, "' either --out or --dir, not both")
            job <- .cliFindJob(pkg, jobname)
            ## --image overrides the spec's container for every target, so a
            ## CI run can point the artifacts at the image it just built.
            image <- opts$image
            if (identical(command, "tes")) {
                task <- tesTask(job, image = image)
                json <- writeTesTask(task, file = opts$out)
                if (is.null(opts$out)) cat(json, "\n")
                else message("wrote ", opts$out)
            } else if (identical(command, "galaxy")) {
                doc <- galaxyTool(job, image = image)
                out <- opts$out %||% paste0(.galaxyToolId(job), ".xml")
                writeGalaxyTool(doc, out, job = job)
                message("wrote ", out)
            } else if (identical(command, "htcondor")) {
                ## Writes the submit file and, beside it, the executable
                ## script the submit file names.
                out <- opts$out %||% paste0(job$name, ".sub")
                htcondorSubmit(job, image = image, file = out)
                script <- file.path(dirname(out),
                                    paste0(job$name, ".sh"))
                message("wrote ", out, " and ", script)
            } else if (kube) {
                k8s <- kubernetesJob(job, image = image, claim = opts$claim)
                text <- writeKubernetesJob(k8s, file = opts$out)
                if (is.null(opts$out)) writeLines(text)
                else message("wrote ", opts$out)
            } else if (nf && !is.null(opts$dir)) {
                writeNextflowModule(job, opts$dir, image = image)
                message("wrote ", opts$dir)
            } else {
                generate <- if (nf)
                    nextflowModule else wdlTask
                text <- generate(job, image = image, file = opts$out)
                if (is.null(opts$out)) cat(text, "\n")
                else message("wrote ", opts$out)
            }
            0L
        },
        run = {
            if (!length(rest))
                stop("command 'run' needs a job name")
            jobname <- rest[[1L]]
            opts <- .parseArgv(rest[-1L])
            job <- .cliFindJob(pkg, jobname)
            workdir <- opts$workdir %||% tempfile("biocjob_")
            opts$workdir <- NULL
            result <- runJob(job, params = opts, workdir = workdir)
            message("workdir: ", result$workdir)
            for (name in names(result$outputs))
                message("output ", name, ": ", result$outputs[[name]])
            if (identical(result$status, 0L)) 0L else 1L
        }
    )
}

.cliFindJob <- function(pkg, jobname) {
    jobs <- findJobs(pkg)
    job <- jobs[[jobname]]
    if (is.null(job))
        stop("job '", jobname, "' not found in ", pkg,
             if (length(jobs)) paste0("; available: ",
                                      paste(names(jobs), collapse = ", "))
             else "; the package declares no jobs")
    job
}
