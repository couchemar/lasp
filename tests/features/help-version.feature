Feature: help and usage output
  Scenario: help command prints general help
    When I run "help"
    Then the exit code is 0
    And stdout contains "Usage:"
    And stdout contains "lasp - Language-Agnostic Structural Parser"
    And stderr is empty
  Scenario: --help prints general help
    When I run "--help"
    Then the exit code is 0
    And stdout contains "Usage:"
    And stdout contains "lasp - Language-Agnostic Structural Parser"
    And stderr is empty
  Scenario: -h prints general help
    When I run "-h"
    Then the exit code is 0
    And stdout contains "Usage:"
    And stdout contains "lasp - Language-Agnostic Structural Parser"
    And stderr is empty
  Scenario: parse --help prints parse help
    When I run "parse --help"
    Then the exit code is 0
    And stdout contains "lasp parse - parse a single file"
    And stdout contains "<file|->"
    And stderr is empty
  Scenario: parse -h prints parse help
    When I run "parse -h"
    Then the exit code is 0
    And stdout contains "lasp parse - parse a single file"
    And stdout contains "<file|->"
    And stderr is empty
  Scenario: query --help prints query help
    When I run "query --help"
    Then the exit code is 0
    And stdout contains "lasp query - filter structural events"
    And stdout contains "<selector>"
    And stderr is empty
  Scenario: query -h prints query help
    When I run "query -h"
    Then the exit code is 0
    And stdout contains "lasp query - filter structural events"
    And stdout contains "<selector>"
    And stderr is empty
  Scenario: parse-dir --help prints parse-dir help
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout contains "lasp parse-dir - parse all files in a directory"
    And stdout contains "<dir>"
    And stderr is empty
  Scenario: parse-dir -h prints parse-dir help
    When I run "parse-dir -h"
    Then the exit code is 0
    And stdout contains "lasp parse-dir - parse all files in a directory"
    And stdout contains "<dir>"
    And stderr is empty
  Scenario: parse-dir --help documents --alternatives and --resemble, not -g
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout does not contain "-g, --grammar"
    And stdout does not contain "accepted but ignored"
    And stdout contains "--grammar-dir"
    And stdout contains "--alternatives"
    And stdout contains "--resemble"
    And stderr is empty
  Scenario: an unrecognized command with --help is a usage error
    When I run "explain --help"
    Then the exit code is 1
    And stdout is empty
    And stderr is "error: unrecognized command\n"
  Scenario: help wins over missing file and grammar
    When I run "parse nonexistent.zig -g nope.toml --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp parse - parse a single file into structural or token events

      Usage:
        lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]

      Arguments:
        <file|->  Source file path, or '-' to read from standard input

      Flags:
        -g, --grammar <path>     Grammar TOML file; without a grammar, raw tokens are printed
            --grammar-dir <dir>  Grammar directory: every grammar runs on a file; on a directory, only those matching by extension
        -n, --node <type>        Emit only events of this type (ASCII case-insensitive) (needs a grammar)
            --names-only         Print the first capture of each event, one per line (needs a grammar)
            --jsonl              Emit NDJSON (one JSON value per line)
            --field <name>       Print one field value per event (e.g. --field callee) (needs a grammar)
            --format <template>  Print one line per event from a template (e.g. {line} {name}) (needs a grammar)
            --alternatives       Emit candidate alternatives for every event (needs a grammar)
            --resemble           Annotate alternatives with grammar-projected token resemblance (needs a grammar)
            --provenance         Emit the pattern index as "pattern": N in JSON (needs a grammar)
            --tokens             Print the grammar's token stream instead of events
            --token-text         With --tokens, add each token's source bytes as "text"

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit
      """
    And stderr is empty
  Scenario: help wins over version when --help comes first
    When I run "--help --version"
    Then the exit code is 0
    And stdout is:
      """
      lasp - Language-Agnostic Structural Parser

      Usage:
        lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]
        lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]
        lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]
        lasp check <grammar>
        lasp agents
        lasp version
        lasp help

      Flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit

      Run 'lasp <command> --help' for the flags of each command.

      Stdin: use '-' as the file path to read source from standard input.

      Grammars are TOML files with sections [language], [keywords], [[patterns]],
      [blocks], [weights], [comments], and [[patterns.constraints]].
      """
    And stderr is empty
  Scenario: help wins over version when --version comes first
    When I run "--version --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp - Language-Agnostic Structural Parser

      Usage:
        lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]
        lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]
        lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]
        lasp check <grammar>
        lasp agents
        lasp version
        lasp help

      Flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit

      Run 'lasp <command> --help' for the flags of each command.

      Stdin: use '-' as the file path to read source from standard input.

      Grammars are TOML files with sections [language], [keywords], [[patterns]],
      [blocks], [weights], [comments], and [[patterns.constraints]].
      """
    And stderr is empty
  Scenario: help short-circuits before reading stdin
    When I run "parse - --help" with stdin:
      """
      fn add() void {}
      """
    Then the exit code is 0
    And stdout is:
      """
      lasp parse - parse a single file into structural or token events

      Usage:
        lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]

      Arguments:
        <file|->  Source file path, or '-' to read from standard input

      Flags:
        -g, --grammar <path>     Grammar TOML file; without a grammar, raw tokens are printed
            --grammar-dir <dir>  Grammar directory: every grammar runs on a file; on a directory, only those matching by extension
        -n, --node <type>        Emit only events of this type (ASCII case-insensitive) (needs a grammar)
            --names-only         Print the first capture of each event, one per line (needs a grammar)
            --jsonl              Emit NDJSON (one JSON value per line)
            --field <name>       Print one field value per event (e.g. --field callee) (needs a grammar)
            --format <template>  Print one line per event from a template (e.g. {line} {name}) (needs a grammar)
            --alternatives       Emit candidate alternatives for every event (needs a grammar)
            --resemble           Annotate alternatives with grammar-projected token resemblance (needs a grammar)
            --provenance         Emit the pattern index as "pattern": N in JSON (needs a grammar)
            --tokens             Print the grammar's token stream instead of events
            --token-text         With --tokens, add each token's source bytes as "text"

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit
      """
    And stderr is empty
  Scenario: no arguments prints one error prefix and the help text on stderr
    When I run with no arguments
    Then the exit code is 1
    And stdout is empty
    And stderr is:
      """
      error: lasp - Language-Agnostic Structural Parser

      Usage:
        lasp parse <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]
        lasp query <selector> <file|-> [-g <grammar.toml> | --grammar-dir <dir>] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp enclosing <file|-> <line> [-g <grammar.toml> | --grammar-dir <dir>] [-n <type>] [--all] [--names-only] [--jsonl] [--field <name>] [--format <template>]
        lasp calibrate <corpus-dir> --grammar-dir <dir> [-o <path>]
        lasp regions <file|-> [--grammar-dir <dir>] [--weights <file>] [--param name=value]... [--jsonl [--evidence]]
        lasp check <grammar>
        lasp agents
        lasp version
        lasp help

      Flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit

      Run 'lasp <command> --help' for the flags of each command.

      Stdin: use '-' as the file path to read source from standard input.

      Grammars are TOML files with sections [language], [keywords], [[patterns]],
      [blocks], [weights], [comments], and [[patterns.constraints]].

      """
  Scenario: --version prints lasp and the version on one line
    When I run "--version"
    Then the exit code is 0
    And stdout is "lasp [VERSION]\n"
    And stderr is empty
  Scenario: -V prints lasp and the version on one line
    When I run "-V"
    Then the exit code is 0
    And stdout is "lasp [VERSION]\n"
    And stderr is empty
  Scenario: version prints lasp and the version on one line
    When I run "version"
    Then the exit code is 0
    And stdout is "lasp [VERSION]\n"
    And stderr is empty
  Scenario: no error text: --help writes stdout only
    When I run "--help"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: -h writes stdout only
    When I run "-h"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: help writes stdout only
    When I run "help"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: parse --help writes stdout only
    When I run "parse --help"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: query --help writes stdout only
    When I run "query --help"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: parse-dir --help writes stdout only
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty
  Scenario: no error text: --help --version writes stdout only
    When I run "--help --version"
    Then the exit code is 0
    And stdout contains "lasp"
    And stdout does not contain "error:"
    And stderr is empty

  Scenario: general help lists the enclosing command
    When I run "help"
    Then the exit code is 0
    And stdout contains "lasp enclosing <file|-> <line>"
  Scenario: general help lists the agents command
    When I run "help"
    Then the exit code is 0
    And stdout contains "  lasp agents\n"

  Scenario: help lists the field and format flags
    When I run "parse --help"
    Then the exit code is 0
    And stdout contains "--field <name>"
    And stdout contains "--format <template>"
    And stderr is empty
  Scenario: parse --help lists --alternatives and --names-only
    When I run "parse --help"
    Then the exit code is 0
    And stdout contains "      --alternatives       Emit candidate alternatives for every event (needs a grammar)\n"
    And stdout contains "      --names-only         Print the first capture of each event, one per line (needs a grammar)\n"
    And stderr is empty
  Scenario: parse-dir --help lists -n, --node
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout contains "  -n, --node <type>        Emit only events of this type (ASCII case-insensitive) (needs a grammar)\n"
    And stderr is empty
  Scenario: query --help lists -n, --node
    When I run "query --help"
    Then the exit code is 0
    And stdout contains "  -n, --node <type>        Emit only events of this type (ASCII case-insensitive) (needs a grammar)\n"
    And stderr is empty
  Scenario: parse-dir --help lists neither --names-only, --tokens nor -g
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout does not contain "--names-only"
    And stdout does not contain "--tokens"
    And stdout does not contain "--grammar <path>"
    And stderr is empty
  Scenario: query --help lists neither --alternatives nor --resemble
    When I run "query --help"
    Then the exit code is 0
    And stdout does not contain "--alternatives"
    And stdout does not contain "--resemble"
    And stderr is empty
  Scenario: every command help ends its flags with the global flags
    When I run "query --help"
    Then the exit code is 0
    And stdout contains "Global flags:\n  -V, --version  Print the version and exit\n  -h, --help     Print help and exit\n"
    And stderr is empty
  Scenario: query --help pins the flag rows
    When I run "query --help"
    Then the exit code is 0
    And stdout contains "Flags:\n  -g, --grammar <path>     Grammar TOML file; --grammar-dir or a matching default grammar can replace it\n      --grammar-dir <dir>  Grammar directory: every grammar runs on a file; on a directory, only those matching by extension\n"
    And stdout contains "      --names-only         Print the first capture of each event, one per line\n"
    And stdout contains "      --provenance         Emit the pattern index as \"pattern\": N in JSON (needs a grammar)\n"
    And stderr is empty
  Scenario: parse-dir --help prints the rendered help
    When I run "parse-dir --help"
    Then the exit code is 0
    And stdout is:
      """
      lasp parse-dir - parse all files in a directory

      Usage:
        lasp parse-dir <dir> [--grammar-dir <dir>] [--jsonl] [--field <name>] [--format <template>]

      Arguments:
        <dir>  Directory to parse

      Flags:
            --grammar-dir <dir>  Grammar directory: every grammar runs on a file; on a directory, only those matching by extension
        -n, --node <type>        Emit only events of this type (ASCII case-insensitive) (needs a grammar)
            --jsonl              Emit NDJSON (one JSON value per line)
            --field <name>       Print one field value per event (e.g. --field callee) (needs a grammar)
            --format <template>  Print one line per event from a template (e.g. {line} {name}) (needs a grammar)
            --alternatives       Emit candidate alternatives for every event (needs a grammar)
            --resemble           Annotate alternatives with grammar-projected token resemblance (needs a grammar)
            --provenance         Emit the pattern index as "pattern": N in JSON (needs a grammar)

      Global flags:
        -V, --version  Print the version and exit
        -h, --help     Print help and exit
      """
    And stderr is empty
