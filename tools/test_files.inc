# Shared test-file classification for the LASP dogfooding report scripts.
# Sourced by tools/dead_code.sh, tools/hot_paths.sh, tools/function_sizes.sh
# and tools/arity_report.sh. A file is a test file when its basename ends in
# one of TEST_FILE_SUFFIXES or is listed in TEST_FILE_NAMES; report scripts
# treat a test file's whole contents as test code (definitions there are not
# production, mentions there are not production mentions).
TEST_FILE_SUFFIXES="_test.zig _test_helpers.zig"
TEST_FILE_NAMES="test_support.zig feature.zig"
export TEST_FILE_SUFFIXES TEST_FILE_NAMES
