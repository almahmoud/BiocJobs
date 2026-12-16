# BiocJobs 0.99.0

* Initial Bioconductor submission.
* Declarative job specifications: a YAML file plus an R script under
  `inst/biocjobs/` describe a package's non-interactive, dispatchable units
  of work (inputs, outputs, typed options, resources, dependencies,
  citations and tests).
* Runtime contract via `jobParams()`: parses `--name value` command-line
  arguments against the specification, applying type coercion, numeric
  bounds, choice validation, defaults and required-parameter checks.
* Local execution with `runJob()` and the self-locating `execJob()` entry
  point used by every generated artifact.
* Generators for GA4GH Task Execution Service (TES) v1.1 tasks
  (`tesTask()`), Galaxy tool wrappers (`galaxyTool()`), Nextflow module
  directories (`writeNextflowModule()`), WDL 1.0 tasks (`wdlTask()`), HTCondor
  submit files (`htcondorSubmit()`) and Kubernetes `batch/v1` Jobs
  (`kubernetesJob()`, `writeKubernetesJob()`), plus a per-package job
  manifest (`jobManifest()`) for registry aggregation.
* `writeNextflowModule()` and `biocjobsCLI() nextflow --dir` write a
  Nextflow module directory (`main.nf`, `meta.yml`, `README.md`) in the
  layout `nextflow module create` produces, which passes
  `nextflow module validate` and can be published to the Nextflow module
  registry. The directory includes nf-test tests generated from the
  specification's `tests:`, plus a `-stub` test. Writing strips a
  `https://doi.org/` or `doi:` prefix from the citation DOI, and stops on
  a job version that is not `MAJOR.MINOR.PATCH`, a job name containing
  `.`, an invalid namespace or a DOI not of the form `10.NNNN/suffix`,
  which the registry rejects.
* Breaking: the module directory is the only Nextflow output.
  `nextflowModule()` is no longer exported, `biocjobsCLI() nextflow`
  requires `--dir` and no longer accepts `--out`, and the GitHub Action
  writes each job's module to `<job>/nextflow/` instead of
  `<job>/<job>.nf`.
* Nextflow modules stage each input file as `<input option>.<format>`
  (via `name:`) instead of reusing its original file name.
* `jobSkeleton()` scaffolds a new job declaration from a template.
* Command-line interface (`biocjobsCLI()`) exposing discovery, validation,
  local runs and every generator for use in automation.
* `--image` on every generator command, so continuous integration can pin
  generated artifacts to the image it just built. The companion GitHub
  Action in the BiocJobs repository does this for a package that declares
  jobs.
* `execJob(values =)`, `cliJobName()` and `jobCommand(style = "cli")` for
  command-line front ends that parse the arguments themselves.
