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
* `writeNextflowModule()` and `biocjobsCLI() nextflow` write a
  Nextflow module directory (`main.nf`, `meta.yml`, `README.md`) in the
  layout `nextflow module create` produces, which passes
  `nextflow module validate` and can be published to the Nextflow module
  registry. The directory includes nf-test tests generated from the
  specification's `tests:`, plus a `-stub` test. Writing strips a
  `https://doi.org/` or `doi:` prefix from the citation DOI, and stops on
  a job version that is not `MAJOR.MINOR.PATCH` (optionally with a
  `-prerelease` suffix), a job name that does not start with a lowercase
  letter or contains `.`, an invalid namespace or a DOI not of the form
  `10.NNNN/suffix`, which the registry or a pipeline's `include` rejects.
* Breaking: the module directory is the only Nextflow output.
  `nextflowModule()` is no longer exported, `biocjobsCLI() nextflow`
  writes the module directory named by `--out` (default `./<job>/`)
  instead of a single `.nf` file, and the GitHub Action
  writes each job's module to `<job>/nextflow/` instead of
  `<job>/<job>.nf`.
* Breaking: a Nextflow module takes one input tuple holding the meta map,
  the files and every option (`tuple val(meta), path(counts), val(design),
  ...`) instead of separate `val` inputs. Input files keep their original
  names under `inputs/` instead of being staged as
  `<input option>.<format>`, so an index such as a `.tbi` stays beside its
  `.vcf.gz` and an output cannot overwrite an input; two file inputs with
  the same name collide. Pass `[]` to leave an optional file input out. File paths reach the script as `${x}`, escaped by
  Nextflow, so file names containing `{ } * ? [` are not supported, and
  option values as plain single-quoted `'${x}'`, so an option value
  containing a single quote, which earlier modules escaped, now breaks the
  command.
* Options may be declared `required: false` without a `default`: they are
  then optional, left off the generated commands when unset, and `NULL` in
  `jobParams()`.
* `jobSkeleton()` scaffolds a new job declaration from a template.
* Command-line interface (`biocjobsCLI()`) exposing discovery, validation,
  local runs and every generator for use in automation.
* `--image` on every generator command, so continuous integration can pin
  generated artifacts to the image it just built. The companion GitHub
  Action in the BiocJobs repository does this for a package that declares
  jobs.
* `execJob(values =)`, `cliJobName()` and `jobCommand(style = "cli")` for
  command-line front ends that parse the arguments themselves.
