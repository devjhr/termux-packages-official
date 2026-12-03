#!/usr/bin/bash

set -euo pipefail

TERMUX_SCRIPTDIR=$(cd "$(realpath "$(dirname "$0")")"; cd ../..; pwd)
cd "$TERMUX_SCRIPTDIR"

TERMUX_ARCH=""
while (( $# != 0 )); do
	case "$1" in
		-h|--help)
			echo "Usage: $0 -a ARCH pkg [pkg ...]"
			exit 0
			;;
		-a)
			if [[ $# -lt 2 ]]; then
				echo "Option '-a' requires an argument." >&2
				exit 1
			fi
			TERMUX_ARCH="$2"
			shift 2
			;;
		--)
			shift
			break
			;;
		-*)
			echo "Unknown option '$1'." >&2
			exit 1
			;;
		*)
			break
			;;
	esac
done

packages=("$@")

if [[ -z "$TERMUX_ARCH" ]]; then
	echo "Option '-a ARCH' is required." >&2
	exit 1
fi

if [[ ${#packages[@]} -eq 0 ]]; then
	exit 0
fi

needs_bootstrap="false"
if ./scripts/run-docker.sh bash -c '
	cd /home/builder/termux-packages || exit 1
	repo_paths=$(python3 -c "import json; print(\" \".join(k for k in json.load(open(\"repo.json\")) if k != \"pkg_format\"))") || exit 1
	for pkg in "$@"; do
		if [ "$pkg" = "tk" ]; then
			exit 0
		fi
		for repo_path in $repo_paths; do
			if [ -d "$repo_path/$pkg" ]; then
				build_order=$(python3 scripts/buildorder.py "$repo_path/$pkg" $repo_paths 2>/dev/null) || build_order=""
				if grep -q "packages/tk$" <<< "$build_order"; then
					exit 0
				fi
				break
			fi
		done
	done
	exit 1
' detect-tk-cycle "${packages[@]}"; then
	needs_bootstrap="true"
fi

needs_sndfile_bootstrap="false"
if ./scripts/run-docker.sh bash -c '
	cd /home/builder/termux-packages || exit 1
	repo_paths=$(python3 -c "import json; print(\" \".join(k for k in json.load(open(\"repo.json\")) if k != \"pkg_format\"))") || exit 1
	for pkg in "$@"; do
		for repo_path in $repo_paths; do
			if [ -d "$repo_path/$pkg" ]; then
				build_order=$(python3 scripts/buildorder.py "$repo_path/$pkg" $repo_paths 2>/dev/null) || build_order=""
				if grep -q "packages/libmpg123$" <<< "$build_order" \
					&& grep -q "packages/libsndfile$" <<< "$build_order" \
					&& grep -q "packages/pulseaudio$" <<< "$build_order"; then
					exit 0
				fi
				break
			fi
		done
	done
	exit 1
' detect-sndfile-cycle "${packages[@]}"; then
	needs_sndfile_bootstrap="true"
fi

if [[ "$needs_bootstrap" == "true" ]]; then
	echo "INFO: Dependency cycle through 'tk' detected, running bootstrap build phases..."
	python_build_script="packages/python/build.sh"
	python_tkinter_subpackage="packages/python/python-tkinter.subpackage.sh"
	python_build_script_backup="$(mktemp)"
	python_tkinter_subpackage_backup="$(mktemp)"
	cp "$python_build_script" "$python_build_script_backup"
	cp "$python_tkinter_subpackage" "$python_tkinter_subpackage_backup"

	restore_python() {
		cp "$python_build_script_backup" "$python_build_script"
		cp "$python_tkinter_subpackage_backup" "$python_tkinter_subpackage"
		rm -f "$python_build_script_backup" "$python_tkinter_subpackage_backup"
	}
	trap restore_python EXIT

	sed -i '/^TERMUX_PKG_BUILD_DEPENDS="tk"$/d' "$python_build_script"
	sed -i 's/ _tkinter//' "$python_build_script"
	sed -i 's/^TERMUX_SUBPKG_DEPENDS=.*/TERMUX_SUBPKG_DEPENDS="tcl"/' "$python_tkinter_subpackage"

	echo "INFO: Bootstrap phase 1/3: building 'harfbuzz' with a tkinter-less 'python'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" harfbuzz

	restore_python
	trap - EXIT

	echo "INFO: Bootstrap phase 2/3: building 'tk' against the new 'harfbuzz'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" tk

	echo "INFO: Bootstrap phase 3/3: rebuilding 'python' with tkinter support..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" python
fi

if [[ "$needs_sndfile_bootstrap" == "true" ]]; then
	echo "INFO: Dependency cycle through 'libsndfile' detected, running bootstrap build phases..."
	mpg123_build_script="packages/libmpg123/build.sh"
	mpg123_subpackage="packages/libmpg123/mpg123.subpackage.sh"
	mpg123_build_script_backup="$(mktemp)"
	mpg123_subpackage_backup="$(mktemp)"
	cp "$mpg123_build_script" "$mpg123_build_script_backup"
	cp "$mpg123_subpackage" "$mpg123_subpackage_backup"

	restore_mpg123() {
		cp "$mpg123_build_script_backup" "$mpg123_build_script"
		cp "$mpg123_subpackage_backup" "$mpg123_subpackage"
		rm -f "$mpg123_build_script_backup" "$mpg123_subpackage_backup"
	}
	trap restore_mpg123 EXIT

	sed -i '/^TERMUX_PKG_BUILD_DEPENDS="pulseaudio"$/d' "$mpg123_build_script"
	sed -i '/^TERMUX_SUBPKG_DEPENDS="pulseaudio"$/d' "$mpg123_subpackage"

	echo "INFO: Bootstrap phase 1/4: building 'libmpg123' without 'pulseaudio'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" libmpg123

	echo "INFO: Bootstrap phase 2/4: building 'libsndfile'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" libsndfile

	echo "INFO: Bootstrap phase 3/4: building 'pulseaudio'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" pulseaudio

	restore_mpg123
	trap - EXIT

	echo "INFO: Bootstrap phase 4/4: rebuilding 'libmpg123' with 'pulseaudio'..."
	./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" libmpg123
fi

echo "INFO: Building requested packages: ${packages[*]}"
./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" "${packages[@]}"
