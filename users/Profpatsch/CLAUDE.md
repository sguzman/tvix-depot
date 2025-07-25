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

- **alacritty-change-color-scheme**: Multi-service desktop automation hub
  - Alacritty theme management with system dark/light mode detection
  - Display brightness control for internal and external monitors
  - OpenTelemetry tracing infrastructure and D-Bus/Varlink protocols
  - See `.claude/CLAUDE-PROJECT-alacritty-change-color-scheme.md` for detailed architecture

- **aliases**: Command-line utility collection for enhanced workflows
  - File search tools with case-insensitive globbing (findia, findial, findian, findiap)
  - System utilities for command inspection and desktop theme management
  - Built with execline and Nix for reliability and reproducibility
  - See `.claude/CLAUDE-PROJECT-aliases.md` for detailed utility reference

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

## Infrastructure

- **NixOS Machine Configurations**: Production server and workstation infrastructure
  - 4-machine topology: haku (server), legosi (website), leguin (backup), rolery (workstation)
  - TVL integration: depot project serves as application layer via `pkgs.vuizvui.profpatsch.tvl.users.Profpatsch.*`
  - Development-to-deployment pipeline: code changes go live via NixOS rebuilds
  - See `/home/philip/vuizvui/machines/profpatsch/.claude/CLAUDE-PROJECT-nixos-machines.md` for detailed architecture and TVL integration patterns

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

**Core Philosophy**: Optimize for clarity and safety over conciseness. Code should be explicit, readable, and resistant to runtime errors.

#### Safety First: Ban Partial Functions

**Never use these dangerous functions** - they crash on edge cases:
```haskell
-- BAD: Partial functions that crash
head [1,2,3]          -- crashes on []
tail [1,2,3]          -- crashes on []
maximum [1,2,3]       -- crashes on []
minimum [1,2,3]       -- crashes on []
fromJust (Just 42)    -- crashes on Nothing
fromRight (Left err)  -- crashes on Left

-- GOOD: Explicit pattern matching
case xs of
  [] -> handleEmpty
  (x:rest) -> useHead x

case myMaybe of
  Nothing -> handleNothing  
  Just value -> useValue value
```

**Use safe alternatives**:
- `maximum1`/`minimum1` for non-empty lists
- Pattern matching instead of `fromJust`/`fromRight`
- Explicit error handling with `annotate "message" & unwrapError`

#### Modern Haskell: Preferred Functions

**Use modern equivalents**:
```haskell
-- OLD           -> NEW
return x         -> pure x
mapM f xs        -> traverse f xs  
mapM_ f xs       -> traverse_ f xs
forM xs f        -> for xs f
forM_ xs f       -> for_ xs f
undefined        -> todo  -- shows warnings until removed
```

#### Explicit Over Clever

**Prefer explicit code over point-free style**:
```haskell
-- BAD: Point-free style (hard to read)
f = map (+1) . filter even . concat

-- GOOD: Explicit pipeline  
f xs = xs
  & concat
  & filter even
  & map (+1)

-- BAD: const obscures intent
const True

-- GOOD: Explicit lambda with type information
\(_ :: Request) -> True
```

**Avoid helper functions that hide logic**:
```haskell
-- BAD: fromMaybe hides the Nothing case
fromMaybe defaultValue myMaybe

-- GOOD: Explicit pattern matching
case myMaybe of
  Nothing -> defaultValue
  Just value -> value
```

#### Type-Safe Length and Containers

**Use specific length functions**:
```haskell
-- BAD: Generic length is dangerous
length (3,4)        -- equals 1 (surprising!)
length (Just 42)    -- equals 1 (surprising!)

-- GOOD: Type-specific length
List.length [1,2,3]
Map.length myMap
Set.length mySet
```

**Use strict containers**:
```haskell
-- BAD: Lazy containers cause space leaks
import Data.Map

-- GOOD: Strict containers
import Data.Map.Strict as Map
import Data.HashMap.Strict as HashMap

-- BAD: O(n²) nub
nub [1,2,1,3,2]

-- GOOD: O(n log n) nubOrd  
nubOrd [1,2,1,3,2]
```

#### Text and ByteString Handling

**Use my-prelude conversion functions**:
```haskell
-- BAD: Raw encoding functions
Data.Text.Encoding.encodeUtf8
Data.Text.Encoding.decodeUtf8

-- GOOD: Explicit error handling variants
textToBytesUtf8           -- safe conversion
bytesToTextUtf8           -- safe with Either result
bytesToTextUtf8Lenient    -- replacement chars for invalid UTF-8
bytesToTextUtf8Unsafe     -- crashes on invalid UTF-8 (discouraged)

-- Lazy/strict conversions
toStrict      -- Text.Lazy -> Text
toLazy        -- Text -> Text.Lazy  
toStrictBytes -- ByteString.Lazy -> ByteString
toLazyBytes   -- ByteString -> ByteString.Lazy
```

#### Left-to-Right Pipeline Style

**Prefer data flow left-to-right**:
```haskell
-- BAD: Backward composition (right-to-left reading)
result = f . g . h $ input

-- GOOD: Forward pipeline (left-to-right reading)
result = input
  & h
  & g  
  & f

-- GOOD: Bind chain for monadic operations
result <- input
  >>= h
  >>= g
  >>= f
```

#### Error Handling Patterns

**Use Data.Error.Tree for structured errors**:
```haskell
-- GOOD: Structured error collection
parseUser :: Json.Value -> Either ErrorTree User
parseUser = Json.parse $ do
  name <- Json.key "name" Json.asText
  age <- Json.key "age" Json.asInt
  pure User{..}

-- GOOD: Error annotation
result <- computation
  & annotate "Failed to process user data"  
  & orAppThrow span
```

#### Module Import Guidelines

**Use qualified imports for common modules**:
```haskell
import Data.Map.Strict as Map
import Data.HashMap.Strict as HashMap  
import Data.Set as Set
import Data.Text as Text
import Data.Aeson as Json
import Data.ByteString.Char8 as Char8
```

#### Function Naming Conventions

**Use clear directional naming**:
```haskell
-- GOOD: Direction is clear
userToJson :: User -> Json.Value
jsonToUser :: Json.Value -> Either ErrorTree User

-- AVOID: Ambiguous direction  
fromUser :: User -> Json.Value  -- from what to what?
```

#### Performance Considerations

**Avoid space leaks**:
```haskell
-- BAD: Lazy Writer accumulates thunks
import Control.Monad.Writer

-- GOOD: CPS Writer prevents space leaks
import Control.Monad.Trans.Writer.CPS

-- GOOD: Multiple maps are fine (compiler optimizes)
result = input
  & map step1
  & map step2  
  & map step3
```

**Reference**: See `.hlint.yaml` for complete rules and detailed explanations.

### Testing Framework

- **Haskell**: hspec with `Test.hs` module for colorful diffs
- **Property testing**: hedgehog for generators
- **Database testing**: tmp-postgres for isolated tests

### Interactive Development with Tmux + GHCi

For rapid iteration with long-running REPL sessions:

```bash
# Start tmux session with better defaults (wider, taller, larger scrollback)
tmux new-session -d -s project-repl -x 120 -y 50
tmux set-option -t project-repl history-limit 10000
tmux send-keys -t project-repl "cabal repl <package>" Enter

# NEVER use sleep! Capture large context instead
tmux capture-pane -t project-repl -S -200 -p

# Send commands to REPL
tmux send-keys -t project-repl "COMMAND_HERE" Enter

# Always capture large context for debugging
tmux capture-pane -t project-repl -S -200 -p

# For really long outputs or complete session history
tmux capture-pane -t project-repl -S - -p

# Reload after file changes
tmux send-keys -t project-repl ":reload" Enter

# Kill session when done
tmux kill-session -t project-repl
```

#### Tmux Capture Best Practices

**Always use large context capture** to see full execution flow:

```bash
# Default: Capture last 200 lines (shows context and results)
tmux capture-pane -t session -S -200 -p

# For complete session history (debugging complex issues)  
tmux capture-pane -t session -S - -p

# Only use small context for quick status checks
tmux capture-pane -t session -S -10 -p

# Save output to file for analysis
tmux capture-pane -t session -S -200 -p > debug-output.txt

# Resize existing session if output is truncated
tmux resize-window -t session -x 120 -y 50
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

**Anti-Pattern**: NEVER use `sleep` commands - they slow down development and don't guarantee operations complete. Use large context capture instead.

**Workflow**: Start session → Test functions → Edit files → `:reload` → Test again → Repeat

### Documentation Research with Hoogle

For comprehensive Haskell library documentation research:

#### Core Research Tools

```bash
# Function signatures and documentation
hoogle search --json "functionName"

# Module-level architecture and guidance  
hoogle search --json "Module.Name"

# Type definitions and constructors
hoogle search --json "TypeName"
```

#### Research Workflow Pattern

1. **Discover functions**: Use `grep` to find what exists in documentation files
   ```bash
   grep -r "functionPattern" /nix/store/*-doc/share/doc/*/html/
   ```

2. **Get precise details**: Use `hoogle search --json` for exact signatures and comprehensive documentation

3. **Cross-reference**: Validate implementation approaches against library design patterns

#### Key Benefits

- **Exact signatures**: No guessing function types or parameters
- **Module context**: Understanding architectural patterns and intended usage
- **Cross-package visibility**: See how types/functions work across Haskell ecosystem  
- **Implementation validation**: Confirm code patterns match library design intent

#### Documentation Sources

- **Nix store**: `/nix/store/*-doc/share/doc/*/html/` contains complete HTML documentation
- **Hoogle JSON**: Structured function/module/type information with links
- **HTML files**: Rich examples and cross-references (often large, use strategic reading)

#### Alternative: Local Hoogle Server

For unrestricted documentation access with rich HTML content:

**Setup:**
```bash
# Start documentation server in tmux
tmux new-session -d -s hoogle-docs
tmux send-keys -t hoogle-docs "hoogle server --local --port 9090" Enter

# Verify server is running
sleep 3 && curl -s http://localhost:9090 | head -10
```

**Research Commands:**
```bash
# Search for modules - comprehensive architectural documentation
curl -s "http://localhost:9090/?hoogle=Network.HTTP.Client" | head -100

# Search for functions - exact signatures and usage examples  
curl -s "http://localhost:9090/?hoogle=setQueryString" | grep -A 20 -B 5 "setQueryString"

# Search for types - constructors and cross-package usage
curl -s "http://localhost:9090/?hoogle=defaultRequest" | grep -A 15 -B 5 "defaultRequest"

# Use byte ranges for large responses
curl -s -r 0-2047 "http://localhost:9090/?hoogle=searchTerm"
```

**Key Benefits:**
- **No tool approval issues** - Direct bash commands bypass permission prompts
- **Rich HTML documentation** - Complete examples, links, and architectural guidance
- **Controllable output** - Use head/tail/grep to manage response sizes
- **Fast access** - Immediate response times with comprehensive results
- **Cross-package visibility** - See functions across entire Haskell ecosystem

**Proven Workflow:** Start server → curl search → grep filter → validate with `hoogle search --json`

**Research methodology**: Always verify library functions via Hoogle before implementation to ensure accurate, idiomatic Haskell code.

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
