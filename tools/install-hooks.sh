#!/bin/sh
# Run once after cloning: commits then pass tools/privacy_check.py first.
cd "$(dirname "$0")/.." && git config core.hooksPath .githooks && echo "Privacy hook on (.githooks/pre-commit)."
