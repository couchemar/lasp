# Release notes

This release moves the build to a new script and changes how reports
are written. Please read the whole page before you upgrade any machine,
because the old flags are gone and the defaults are different now.

## Building

Run the build script from the root of the checkout:

```bash
export TARGET=release
cd build
echo "start"
```

The script prints one line per step and stops at the first error it
finds. When it finishes, the report sits in the output folder next to
the logs of the last run.

## Reading the report

```python
import json

def load(path):
    with open(path) as fh:
        return json.load(fh)
```

- Each entry names one step of the build
- Entries keep the order in which the steps ran
- Missing entries mean the step was skipped

That is all there is to it for now, and the next release will add more.
