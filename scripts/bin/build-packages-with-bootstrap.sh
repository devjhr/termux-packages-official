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

export TERMUX_ARCH
export TERMUX_SCRIPTDIR

mapfile -t repo_paths < <(python3 -c 'import json; print("\n".join(k for k in json.load(open("repo.json")) if k != "pkg_format"))')

repo_path_for_pkg() {
	local pkg="$1" repo_path
	for repo_path in "${repo_paths[@]}"; do
		if [[ -d "$repo_path/$pkg" ]]; then
			echo "$repo_path"
			return 0
		fi
	done
	return 1
}

needs_bootstrap="false"
for pkg in "${packages[@]}"; do
	if [[ "$pkg" == "tk" ]]; then
		needs_bootstrap="true"
		break
	fi
	repo_path="$(repo_path_for_pkg "$pkg")" || continue
	build_order="$(python3 scripts/buildorder.py "$repo_path/$pkg" "${repo_paths[@]}" 2>/dev/null)" || build_order=""
	if grep -q 'packages/tk$' <<< "$build_order"; then
		needs_bootstrap="true"
		break
	fi
done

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

echo "INFO: Building requested packages: ${packages[*]}"
./scripts/run-docker.sh -d ./build-package.sh -f -C -a "$TERMUX_ARCH" "${packages[@]}"
