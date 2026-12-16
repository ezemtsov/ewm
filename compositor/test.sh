#!/bin/sh -e
# Builds EWM from this checkout and runs it.
# Usage: test.sh [INIT_DIRECTORY] [EMACS_PATH]

# EMACS_PATH is an executable or an Emacs source tree.
emacs=${2:-emacs}
if [ -d "$emacs" ]; then
    emacs=$emacs/src/emacs
fi

cargo build --release --features screencast

export EWM_MODULE_PATH="$PWD/target/release/libewm_core.so"
export RUST_LOG="${RUST_LOG:-ewm=debug,smithay=warn}"

exec "$emacs" --fg-daemon \
    -L ../lisp \
    --eval '(setq load-prefer-newer t)' \
    -l ewm \
    -f ewm-start-module \
    ${1:+"--init-directory=$1"}
