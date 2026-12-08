#!/bin/bash
echo start
cd work
ls files
mkdir out
echo ready
python3 - <<'PY'
def main(x):
    for i in x:
        import os
    return x
def other(y):
    for j in y:
        import sys
    return y
PY
echo done
cd back
ls logs
mkdir tmp
echo bye
