# Copyright 2026 Walter Luo
# SPDX-License-Identifier: Apache-2.0
# Step shell of ci.yml that also keeps the step's output, for the regression record (ci_record.py):
#   shell: bash .github/scripts/keep_output.sh NAME {0}
set -o pipefail
mkdir -p "$GITHUB_WORKSPACE/ci-evidence"
bash -e "$2" 2>&1 | tee "$GITHUB_WORKSPACE/ci-evidence/$1.txt"
