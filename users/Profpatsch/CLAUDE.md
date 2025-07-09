# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

This is Profpatsch's personal development repository containing experimental projects and utilities. The philosophy is "optimize f\*\*\*ing around, in order to optimize finding out" - code here is explicitly "do not try at work" unless noted otherwise.

## Development Environment

### Primary Build System: Nix

- Enter development environment: `nix-shell`
- Individual projects have `default.nix` files for building
- Environment variables are set in `shell.nix` (see DEPOT_ROOT, PROFPATSCH_ROOT)
- You can build everything with `nix-build` by running `nix-build ~/depot -A users.Profpatsch.<package>`.

### Multi-Package Haskell Project

- Managed via `cabal.project` with 15+ packages
- Interactive development: `cabal repl <package-name>`
- Build all: `cabal build all`
- Test all: `cabal test all`

### File Operations Rules

**NEVER use `cd` commands** - Always use absolute paths in commands instead:

```bash
# BAD:
cd /home/philip/depot/users/Profpatsch && git add .claude/CLAUDE-git.md

# GOOD:
git add /home/philip/depot/users/Profpatsch/.claude/CLAUDE-git.md
```

- Use tools like `Read`, `Edit`, `Write` with absolute paths
- For bash commands, specify full paths instead of changing directories
- Maintain awareness of working directory context without changing it

### Service Management (for whatcd-resolver)

- Background services via ninja: `ninja run-services`
- Main application: `ninja run`
- Uses s6 for service supervision

## Key Projects and Architecture

### Core Libraries

- **my-prelude**: Battle-tested Haskell prelude (30k+ lines in production)

  - Provides "left-to-right Haskell" style utilities
  - Contains modules for JSON, testing, errors, pretty printing
  - See `.claude/CLAUDE-PROJECT-my-prelude.md` for detailed architecture and module documentation

- **netencode**: Custom serialization format (alternative to JSON/bencode)
  - Human-readable, pipe-friendly format
  - Supports nested records, sum types, scalars, lists

### Applications

- **whatcd-resolver**: Web service for torrent resolution

  - Requires API keys and Transmission daemon setup
  - Uses ninja build system with service management
  - See `.claude/CLAUDE-PROJECT-whatcd-resolver.md` for detailed architecture and migration notes

- **sqlitefs**: FUSE filesystem mounting SQLite tables as directories

  - Read-write for tables, read-only for views

- **lyric**: Music timing tools with VS Code extension
  - TypeScript/Node.js based with MPV integration

- **my-tools**: Collection of command-line utilities for everyday workflows
  - **copy**: File template management with smart completion
    - `copy template FILE NAME` - Create new file using existing file as template
    - Prevents overwriting, provides intelligent filename suggestions
  - **qr-code**: QR code generation and display  
    - `qr-code show QR_TEXT` - Generate and display QR code in GUI dialog
    - Uses qrencode + gtkdialog (configured via `QR_CODE_TOOLS` JSON env var)
  - **camera**: Photo/video metadata management
    - `camera set-creation-date copy-single-file FROM TO` - Copy creation dates between files
    - `camera set-creation-date copy-dir SOURCE_DIR TARGET_FILES..` - Batch process by filename matching
    - Essential for post-processing converted videos to restore original timestamps
    - Uses exiftool (configured via `CAMERA_TOOLS` JSON env var)
  - **Additional modules**: Form.hs (Brick TUI demo), Varlink.hs (protocol server implementation)
  - **Architecture**: JSON env var tool configuration, my-prelude integration, optparse-simple CLI
  - **Build**: Nix wraps executables with external tools, auto-generates shell completions

## Specialist Agent System

**IMPORTANT**: For specialized tasks, delegate to expert agents in the `.claude/` directory:

### Agent Dispatch Rules

**Git Operations** → **ALWAYS delegate to `.claude/CLAUDE-git.md`**
- Creating any git commit
- Analyzing git history
- Commit message formatting
- Git workflow questions

### Agent Invocation Pattern
```
Use the Task tool to spawn specialist agent:
"[Task description]. Follow the specialized guidance in .claude/CLAUDE-[agent].md."
```

**Example**:
```
Task: "Create a git commit for the new feature. Follow the depot commit conventions and scope format in .claude/CLAUDE-git.md."
```

### Git Workflow (Always Delegate)

**CRITICAL**: All git operations must be delegated to `.claude/CLAUDE-git.md`

The git agent ensures:
- **72-character limit** enforcement for subject line
- **Depot-wide conventions** from `../../docs/CONTRIBUTING.md`
- **Proper scope format**: `users/Profpatsch/<project>`
- **WHAT and WHY** explanation in commit body
- Consistent git history practices

### Quick Reference
```
feat(users/Profpatsch/<project>): description under 72 characters

Explanation of WHAT the change does and WHY it was made, focusing
on reasoning and problem context rather than listing changes.

🤖 Generated with [Claude Code](https://claude.ai/code)

Co-Authored-By: Claude <noreply@anthropic.com>
```

**Always delegate git operations to the specialist agent!**

## Code Style and Standards

### Haskell Conventions (enforced by .hlint.yaml)

- **Left-to-right style**: Prefer `&`, `<&>`, `>>=` over backwards composition
- **Explicit over clever**: Avoid point-free style, prefer explicit arguments
- **Function naming**: Use `aToB` style instead of `B.fromA`
- **Error handling**: Use Data.Error.Tree for structured error reporting
- **Avoid "bad" functions**: No `fst`/`snd`, prefer pattern matching

### Testing Framework

- **Haskell**: hspec with `Test.hs` module for colorful diffs
- **Property testing**: hedgehog for generators
- **Database testing**: tmp-postgres for isolated tests

### Interactive Development with Tmux + GHCi

For rapid iteration with long-running REPL sessions:

```bash
# Start tmux session with REPL
tmux new-session -d -s project-repl
tmux send-keys -t project-repl "cabal repl <package>" Enter

# Wait and capture output
sleep 3 && tmux capture-pane -t project-repl -p

# Send commands to REPL
tmux send-keys -t project-repl "COMMAND_HERE" Enter

# Capture output after commands
tmux capture-pane -t project-repl -p

# Reload after file changes
tmux send-keys -t project-repl ":reload" Enter

# Kill session when done
tmux kill-session -t project-repl
```

#### Multi-line Input with tmux send-keys

When sending multi-line inputs to a tmux pane, use the following strategies:

```bash
# Option 1: Escape newlines with quotes
tmux send-keys -t project-repl "long command with \
multiple lines \
and continuation" Enter

# Option 2: Use single quoted string
tmux send-keys -t project-repl '
multiline
input
goes here
' Enter
```

**Workflow**: Start session → Test functions → Edit files → `:reload` → Test again → Repeat

### Build Commands by Project Type

#### Haskell Projects

```bash
cabal repl <package>          # Interactive development
cabal build <package>         # Build specific package
cabal test <package>          # Run tests for package
```

#### Web Services (whatcd-resolver)

```bash
ninja run-services           # Start background services
ninja run                    # Start main application
```

#### TypeScript Projects (lyric, declib)

```bash
ninja                        # Build TypeScript
npm test                     # Run tests (if available)
```

## Important Environment Setup

### whatcd-resolver Requirements

- Transmission daemon must be running (can be forwarded from the server with ssh port forwarding)
- API keys required (configured via environment)
- Download directory: `/home/philip/tmp/a/seeding`

### Tool Dependencies

- QR code tools configured via `QR_CODE_TOOLS` JSON env var
- Camera tools via `CAMERA_TOOLS` JSON env var
- External tools like exiftool, pg_format available in shell

## Common Development Patterns

### Error Handling

- Use `Data.Error.Tree` for collecting and displaying errors
- `ValidationParseT` monad transformer for parsing with validation
- Prefer explicit error types over exceptions

### Module Structure

- Libraries in `my-prelude` for reusable utilities
- Applications in separate directories with their own cabal files
- Shared utilities via the monorepo structure

### Testing

- Each package has its own test suite
- Use hedgehog for property-based testing
- Database tests use tmp-postgres for isolation

## File Naming and Organization

- Haskell: CamelCase modules following directory structure
- TypeScript: kebab-case for files, camelCase for identifiers
- Nix: kebab-case for derivation names
- Each major component has its own directory with README.md
