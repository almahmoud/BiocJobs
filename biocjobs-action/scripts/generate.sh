#!/usr/bin/env bash
# Generate every BiocJobs wrapper for one package.
#
#   PACKAGE_DIR  package source directory (default: .)
#   OUT_DIR      output directory (default: ./wrappers)
#   JOB_NAMES    space-separated job names; empty means all
#   JOBS_FILE    "<job>\t<image>" lines from plan_jobs.py, used instead of
#                JOB_NAMES. A job with an image is generated inside it and
#                keeps the container its YAML declares.
#   IMAGE        run R inside this image; empty uses the host Rscript
#   PINNED       image reference written into the wrappers via --image
set -euo pipefail

pkg_host=$(cd "${PACKAGE_DIR:-.}" && pwd)
mkdir -p "${OUT_DIR:-wrappers}"
out_host=$(cd "${OUT_DIR:-wrappers}" && pwd)

# Run R inside an image, or with the host Rscript when the image is empty.
use() {
    run_image=$1
    if [ -n "$run_image" ]; then
        pkg=/pkg
        out=/out
    else
        pkg=$pkg_host
        out=$out_host
    fi
}
rscript() {
    if [ -n "$run_image" ]; then
        docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e PKG="$pkg" \
            -v "$pkg_host:/pkg:ro" -v "$out_host:/out" -w /pkg \
            "$run_image" Rscript "$@"
    else
        PKG=$pkg Rscript "$@"
    fi
}
cli() { rscript -e 'BiocJobs::biocjobsCLI()' "$@"; }

names=()
declared=()
if [ -n "${JOBS_FILE:-}" ]; then
    while IFS=$'\t' read -r job image; do
        names+=("$job")
        declared+=("$image")
    done < "$JOBS_FILE"
else
    use "${IMAGE:-}"
    if [ -n "${JOB_NAMES:-}" ]; then
        listing=$(printf '%s\n' $JOB_NAMES)
    else
        listing=$(rscript -e \
            'cat(names(BiocJobs::findJobs(Sys.getenv("PKG"))), sep = "\n")')
    fi
    while read -r job; do
        [ -z "$job" ] || { names+=("$job"); declared+=(""); }
    done <<<"$listing"
fi
if [ "${#names[@]}" -eq 0 ]; then
    echo "::error::No jobs declared under ${PACKAGE_DIR:-.}/inst/biocjobs."
    exit 1
fi

# A declared container must provide R and BiocJobs: the wrappers run
# BiocJobs::execJob() inside it.
default_image=${IMAGE:-}
for i in "${!names[@]}"; do
    image=${declared[$i]}
    [ -n "$image" ] || continue
    [ -n "$default_image" ] || default_image=$image
    if ! docker image inspect "$image" >/dev/null 2>&1 \
        && ! docker pull --quiet "$image" >/dev/null; then
        echo "::error::Cannot pull $image, the container ${names[$i]} declares."
        exit 1
    fi
    use "$image"
    if ! rscript -e 'if (!requireNamespace("BiocJobs", quietly = TRUE)) quit(status = 1)'; then
        echo "::error::$image, the container ${names[$i]} declares, does not have BiocJobs installed."
        exit 1
    fi
done
# Jobs without a declared container need the built image or the host.
for image in "${declared[@]}"; do
    [ -n "$image" ] || default_image=${IMAGE:-}
done

use "$default_image"
cli validate "$pkg"

for i in "${!names[@]}"; do
    job=${names[$i]}
    echo "::group::$job"
    mkdir -p "$out_host/$job"
    flags=()
    if [ -n "${declared[$i]}" ]; then
        use "${declared[$i]}"
        echo "Using the container $job declares: ${declared[$i]}"
    else
        use "${IMAGE:-}"
        [ -z "${PINNED:-}" ] || flags=(--image "$PINNED")
    fi
    for target in galaxy tes wdl htcondor kubernetes; do
        case $target in
            galaxy)     ext=xml ;;
            tes)        ext=tes.json ;;
            wdl)        ext=wdl ;;
            htcondor)   ext=sub ;;
            kubernetes) ext=k8s.yaml ;;
        esac
        cli "$target" "$pkg" "$job" --out "$out/$job/$job.$ext" \
            ${flags[@]+"${flags[@]}"}
    done
    # A module directory (main.nf, meta.yml, README.md, tests/), as the
    # Nextflow module registry expects. The registry is stricter than the
    # job spec (version, name, DOI): the CLI exits 3 when it would refuse
    # the module, which must not stop the other jobs. Any other failure
    # does.
    # A declared container may carry a BiocJobs from before module
    # directories (no --dir): write main.nf alone there.
    status=0
    if rscript -e 'quit(status = !("writeNextflowModule" %in% getNamespaceExports("BiocJobs")))'; then
        cli nextflow "$pkg" "$job" --dir "$out/$job/nextflow" \
            ${flags[@]+"${flags[@]}"} || status=$?
    else
        echo "::warning::BiocJobs in ${run_image:-the host R} predates Nextflow module directories; wrote main.nf only for $job."
        mkdir -p "$out_host/$job/nextflow"
        cli nextflow "$pkg" "$job" --out "$out/$job/nextflow/main.nf" \
            ${flags[@]+"${flags[@]}"} || status=$?
    fi
    if [ "$status" -eq 3 ]; then
        echo "::warning::Skipped the Nextflow module of $job: the Nextflow module registry would refuse it (see the error above)."
    elif [ "$status" -ne 0 ]; then
        echo "::error::Generating the Nextflow module of $job failed."
        exit "$status"
    fi
    echo "::endgroup::"
done

use "$default_image"
cli manifest "$pkg" --out "$out/manifest.json"
find "$out_host" -type f | sort
