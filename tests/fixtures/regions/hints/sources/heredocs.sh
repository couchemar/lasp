echo start
python - <<'PY'
def main(x):
    for i in x:
        import os
    return x
def other(y):
    for j in y:
        import sys
    return y
PY
echo middle
python - <<END
def main(x):
    for i in x:
        import os
    return x
def other(y):
    for j in y:
        import sys
    return y
END
echo done
