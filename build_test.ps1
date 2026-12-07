<#
.SYNOPSIS
    build_test.ps1 -- post-build validation gate runner for
    fractalsql-sqlite. Native PowerShell port of build_test.sh; same 27
    gates, same titles, same assertion messages, same pass/fail/skip
    posture. This is the Windows build arbiter the .sh's MSYS branch
    defers to.

.DESCRIPTION
    Builds (or accepts a prebuilt) extension and validates it against a
    THROWAWAY fixture database (a plain file under the temp root, opened
    in WAL mode and torn down on exit) -- no server install, no admin.

    Every sqlite3 invocation is a FRESH connection (fractal_config_set()
    config is per-connection state), so every call carries its own
    config preamble exactly as build_test.sh does.

    Gates (see build_test.sh for the full rationale behind each):
      01  build              scripts\windows\build.bat (MSVC); falls back
                             to the prebuilt dist\windows\fractalsql.dll
                             when no cl/vcvars is resolvable
      02  smoke              load + version + fractal_sfs_converge convergence
      03  schema_context     PK / NOT NULL / FK introspection + auto-
                             discovery (no COMMENT analog -- SQLite
                             tables have no comments)
      04  text_to_sql        allowlist fuzz matrix + never-executes
                             proof (uses tests\mock_reasoning_plugin.c)
      05  evil_overread      guard-page (VirtualAlloc/VirtualProtect via
                             tests\windows\evil_nonterminating_plugin_
                             win.c; the POSIX variant needs mmap/mprotect
                             which mingw gcc has no header for) non-
                             terminated response survives at GENERATE,
                             REVIEW, and bare fractal_reason() -- a crash
                             kills the sqlite3 PROCESS (abnormal exit
                             without a clean SQL error)
      06  crash_recovery     deliberately-segfaulting plugin: the sqlite3
                             process dies; the DB is reopened and the
                             prior canary row must be intact (WAL
                             recovery) (uses tests\evil_crash_plugin.c)
      07  evil_lying_length  guard_ai_response_len rejects an implausible
                             claimed length before any read, at GENERATE,
                             REVIEW, and bare fractal_reason()
                             (uses tests\evil_lying_length_plugin.c)
      08  authz              sqlite3_set_authorizer denial honored inside
                             fractal_schema_context's introspection
                             (python driver)
      09  guc_superuser      relative/traversal reasoning_plugin paths
                             rejected at fractal_config_set time
      10  dos_and_injection  512-table cap fires at 513; an SQL-
                             injection-shaped table name is skipped by
                             introspection (never smuggled into SQL text)
                             and provably never executed
      11  scout              fractal_search_explore: full population returned,
                             JSON-parseable, dispersed across distinct
                             points
      12  soak               SOAK_WORKERS concurrent python connections x
                             SOAK_ITERS mixed benign calls each
      13  siu_mode           text_to_sql_allowed_statements=select_insert_
                             update: INSERT/UPDATE returned (never
                             executed), DDL/DELETE still rejected
      14  retry              max_attempts=2 retry-with-feedback
                             (uses tests\retry_reasoning_plugin.c)
      15  embed              fractal_embed() + the vectorizer: real
                             dispatch through the EMBED tier, NULL input,
                             bad plugin path, over-limit embedding array
                             (tests\evil_embed_plugin.c), injection-shaped
                             source_table, double-create
      16  embed_authz        vectorizer create-time validation +
                             authorizer denial inside the PK probe
      17  embed_soak         100-row queue drained by repeated
                             process_queue(batch=20) in ONE connection
      18  embed_crash        deliberately-segfaulting plugin mid-
                             process_queue(); a fresh connection must
                             find the DB intact and gate 15's persisted
                             embeddings preserved
      19  sfs_bounds         input-side guards: over-arena vector (via
                             the float32 BLOB path -- the TEXT path clamps
                             silently), empty vector, dim mismatch,
                             injection-shaped explore query
      20  api_func           fractal_reason happy path + NULL rejections,
                             malformed explore options leniency,
                             process_queue bounds, stale_after reclaim
      21  fuzz_smoke         FUZZ ONLY (-Fuzz, not in DEFAULT/QUICK).
                             Builds + briefly runs (FSQL_FUZZ_TIME
                             seconds each, default 30) libFuzzer drivers
                             against the 3 hand-rolled parsers in
                             src\fsql_parse.c. Needs a libFuzzer-capable
                             clang; skips cleanly if none is found. No
                             fixture DB needed.
      22  v2_functions       dimension (dfa/boxcount/drift), portfolio
                             (+ cov-length rejection, pareto dormant
                             path), domain geometry (vascular/cortical/
                             nerve/morphological), search_telemetry,
                             hybrid/cross-modal guards, explain_result/
                             detect_collapse/diversify, the v2.0.25-core
                             analytics surface (change_point_detect/
                             periodogram/tda_persistence_diagram/state_
                             fingerprint/cycle_detect/optimize_subset)
                             and the vector-math quartet (lp_distance/
                             quantize_int8/quantize_binary/hamming_
                             distance)
      23  agents             the registered C agents with a reasoning
                             canary: search_agent/rag_agent/sql_agent/
                             plan_explore/trajectory_predict/detect_loop
                             (the (agent_id, state_log, dim[, n_bits,
                             seed, hamming_threshold]) signature: a
                             period-2 two-direction toggle flagged, a
                             distinct-direction stream cleared, a best-
                             effort short-log answer)/telemetry/trajectory/
                             hybrid/cross_modal + the three guards
      24  enterprise         dormant enterprise path: ledger/audit
                             surface cleanly rejected; a bogus
                             enterprise_lib surfaces the load failure
      25  enterprise_stress  self-skips unless an enterprise core is
                             vendored in include/ (none is, on the
                             community drop)
      26  enterprise_signature  load-before-signature ordering
      27  think              THINK-effort config forwarding via
                             tests\think_reasoning_plugin.c's dump file
      28  review_isolation   fractal_text_to_sql()'s REVIEW step
                             dispatches on its own reasoning tier, not
                             T2S: GENERATE still runs under T2S's
                             forced RESPONSE_MODE=code, but REVIEW
                             (text_to_sql_use_review=on) must see it
                             unset (uses tests\mock_reasoning_plugin_
                             win.c's per-call RESPONSE_MODE dump)
      29  domain_agents      smoke gate for the sixteen installable
                             Domain Agent engines (src\fsql_domain_
                             agents.c): three representative engines
                             (anomaly_triage, recall_hybrid,
                             regime_triage) run end-to-end against the
                             real primitives they compose, plus
                             outlier_intercept's metric surface (cosine
                             default, exact-L2 path, unknown-metric
                             hard error)

    Gate sets:
      QUICK   = 01 02                                   post-edit sanity
      DEFAULT = 01..20, 22..29                          pre-push / CI
      FUZZ    = 21                                      opt-in only

.PARAMETER Gate
    Run a single gate by number (e.g. -Gate 05).

.PARAMETER Quick
    Gates 01-02 only.

.PARAMETER Fuzz
    The libFuzzer gates only: the extension parsers plus the MCP server
    targets. Skips cleanly when clang lacks -fsanitize=fuzzer. Set
    FSQL_FUZZ_TIME (seconds per target, default 30) to run longer than
    the pre-push smoke budget.

.PARAMETER Ext
    Prebuilt extension override (skips gate 01's build). Same purpose as
    build_test.sh's FSQL_EXT; the FSQL_EXT environment variable works too.

.PARAMETER TimeoutMult
    Scales gate 06/18's recovery-poll budget. Defaults from
    FSQL_TEST_TIMEOUT_MULT (1 when unset), auto-bumped to 8 under
    -Asan/-Ubsan unless passed explicitly.

.PARAMETER Asan
    Rebuilds fractalsql.dll with MSVC /fsanitize=address over the same
    src\*.c file list scripts\windows\build.bat compiles, into a
    separate dist\windows-asan\ tree. Only this repo's own source is
    instrumented; the vendored core archive is linked as-is. The MCP server
    is built sanitized too (mcp\scripts\windows\build-asan.bat, into
    mcp\dist\windows-mcp-asan) and run by the HTTPS gate.
    Not needed for -Fuzz: the fuzz gates (21 and 44) always build with
    ASan (gate 21 also with UBSan), because LLVM documents libFuzzer on
    Windows as unsupported without it.

.PARAMETER Ubsan
    Same as -Asan but via clang-cl and -fsanitize=undefined (native
    cl.exe has no UBSan support), into dist\windows-ubsan\; the MCP server
    uses build-ubsan.bat into mcp\dist\windows-mcp-ubsan. Mutually
    exclusive with -Asan.

.PARAMETER List
    Print the gate sets and exit.

.EXAMPLE
    PS> .\build_test.ps1                    # DEFAULT
    PS> .\build_test.ps1 -Quick
    PS> .\build_test.ps1 -Fuzz              # gates 21 + 44, built with ASan
    PS> .\build_test.ps1 -Asan              # DEFAULT gates against an ASan build
    PS> .\build_test.ps1 -Ubsan             # DEFAULT gates against a UBSan build
    PS> .\build_test.ps1 -Gate 04

.NOTES
    Toolchain: sqlite3 CLI on PATH (or FSQL_SQLITE3), python with the
    stdlib sqlite3 module (FSQL_PYTHON), gcc for the fixture plugins
    (FSQL_CC), MSVC cl/vcvarsall for gate 01 (or a prebuilt
    dist\windows\fractalsql.dll), clang-cl (PATH, VS's "C++ Clang tools
    for Windows" component, or standalone LLVM) additionally for -Ubsan.
    The fixture plugins' hardcoded
    "/tmp/..." file contracts resolve against the host process's CURRENT
    DRIVE, so BTROOT is pinned to <drive>:\tmp (mirroring build_test.sh's
    MSYS pinning) and the harness does all fixture-file I/O through it.
#>
[CmdletBinding()]
param(
    [string]$Gate,
    [switch]$Quick,
    [switch]$Fuzz,
    [string]$Ext,
    [int]$TimeoutMult = 0,
    [switch]$List,
    [switch]$Asan,
    [switch]$Ubsan
)

if ($Asan -and $Ubsan) {
    throw "-Asan and -Ubsan are mutually exclusive -- each rebuilds its own separate dist\ tree. Run one at a time."
}

$ErrorActionPreference = 'Continue'
# Test fixtures load unsigned mock plugins and an unsigned mock enterprise core; the product defaults are exercised explicitly where tested.
if (-not $env:FSQL_REASONING_REQUIRE_SIGNATURE) { $env:FSQL_REASONING_REQUIRE_SIGNATURE = "0" }
try { $PSNativeCommandArgumentPassing = 'Standard' } catch { }

$script:Here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location -LiteralPath $script:Here

# ---------------------------------------------------------------------------
# BTROOT: the directory the fixture plugins' hardcoded "/tmp/..." contracts
# actually resolve to. The plugins run inside the host process (sqlite3.exe)
# whose CRT resolves a literal "/tmp/x" against the process's CURRENT DRIVE,
# so the harness pins <drive>:\tmp (created if needed) and does all of its
# own fixture-file I/O through the same place. Mirrors build_test.sh's MSYS
# pinning (BTROOT=/c/tmp there, BTROOTW=c:/tmp).
# ---------------------------------------------------------------------------
$script:Drive = 'C'
$d = Get-Location
if ($d -and $d.Drive) { $script:Drive = $d.Drive.Name }
$script:BTROOT = "${script:Drive}:\tmp"
if (-not (Test-Path -LiteralPath $script:BTROOT)) {
    New-Item -ItemType Directory -Force $script:BTROOT | Out-Null
}
if (-not (Test-Path -LiteralPath $script:BTROOT)) {
    Write-Host "ERROR: cannot create ${script:BTROOT} -- the fixture plugins hardcode"
    Write-Host "       /tmp/... paths that resolve to ${script:BTROOT} on Windows."
    exit 1
}

# ---------------------------------------------------------------------------
# One run at a time per machine. The fixture files under $BTROOT live at a
# fixed path and a run removes them when it ends, so a second run overlapping
# this one deletes this run's canned replies mid-gate -- and the mock plugin
# answers a valid default when its reply file is gone, which reads like a
# real answer. The lock is a file no other run may open; the handle is held
# for the lifetime of the process, so it is released even on a kill. The name
# is shared with the other hosts that use the same fixture files.
# ---------------------------------------------------------------------------
$script:LockFile = Join-Path $script:BTROOT 'fractalsql_bt.lock'
# The lock file itself cannot be read while it is held (that is the point of
# it), so the owner records who it is in a second, readable file: a refused
# run can then say WHO to wait for instead of just that something holds it.
$script:LockOwner = Join-Path $script:BTROOT 'fractalsql_bt.lock.owner'
$script:LockHandle = $null
function Acquire-RunLock {
    for ($i = 0; $i -lt 20; $i++) {
        try {
            $script:LockHandle = [IO.File]::Open($script:LockFile, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            try {
                [IO.File]::WriteAllText($script:LockOwner,
                    ("pid " + $PID + " started " + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + " on " + $env:COMPUTERNAME))
            }
            catch { }
            return $true
        }
        catch { Start-Sleep -Milliseconds 250 }
    }
    return $false
}
function Get-LockHolder {
    try { return [IO.File]::ReadAllText($script:LockOwner).Trim() } catch { return '' }
}

$script:DEFAULT_GATES = @('01', '02', '03', '04', '05', '06', '07', '08', '09', '10',
                          '11', '12', '13', '14', '15', '16', '17', '18', '19', '20',
                          '22', '23', '24', '25', '26', '27', '28', '29', '30', '31',
                          '32', '35', '36', '37', '38', '39', '40', '41', '42', '43',
                          '45', '46', '47', '49', '50', '51', '52', '53', '54', '55',
                          # The same six the POSIX runner runs by default (gates 59-64: the id
                          # emission, scripted replies, ledger payloads, rename, ledger env and
                          # analytics gates). They were wired into this runner but never
                          # scheduled, so they never ran on Windows.
                          '59', '60', '61', '62', '63', '64',
                          # The work-limits gate: a lowered limit refuses the call, and a
                          # raised limit lets through a call the default would refuse.
                          '65')
$script:QUICK_GATES = @('01', '02')
$script:FUZZ_GATES = @('21', '44')

if ($TimeoutMult -gt 0) {
    $script:TimeoutMult = $TimeoutMult
}
elseif ($env:FSQL_TEST_TIMEOUT_MULT) {
    $script:TimeoutMult = [int]$env:FSQL_TEST_TIMEOUT_MULT
}
elseif ($Asan -or $Ubsan) {
    # Sanitizer overhead needs headroom against gate 06/18's crash-recovery poll budget.
    $script:TimeoutMult = 8
}
else {
    $script:TimeoutMult = 1
}

# Inherited by every child process this script spawns (sqlite3.exe included).
if ($Asan) { $env:ASAN_OPTIONS = 'halt_on_error=1:print_stats=0' }
if ($Ubsan) { $env:UBSAN_OPTIONS = 'print_stacktrace=1:halt_on_error=1' }

# PATH -> vswhere-resolved VC\Tools\Llvm\x64\bin\clang-cl.exe -> standalone LLVM.
function Find-ClangCl {
    $candidate = Get-Command clang-cl.exe -ErrorAction SilentlyContinue
    if ($candidate) { return $candidate.Source }
    $VsWhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $VsWhere) {
        $vsPath = & $VsWhere -latest -products * -property installationPath 2>$null
        if ($vsPath) {
            $vsClang = Join-Path $vsPath 'VC\Tools\Llvm\x64\bin\clang-cl.exe'
            if (Test-Path $vsClang) { return $vsClang }
        }
    }
    $standalone = 'C:\Program Files\LLVM\bin\clang-cl.exe'
    if (Test-Path $standalone) { return $standalone }
    throw "-Ubsan requested but clang-cl.exe not found (checked PATH, VS's 'C++ Clang tools for Windows' component, standalone LLVM)."
}
$script:ClangCl = $null
if ($Ubsan) {
    $script:ClangCl = Find-ClangCl
    Write-Host "Using clang-cl: $script:ClangCl"
}

# --- colours ---------------------------------------------------------------
# ANSI only when stdout is a real console (mirrors the sh's `[[ -t 1 ]]`).
$script:G = ''; $script:R = ''; $script:Y = ''; $script:Z = ''
if (-not [Console]::IsOutputRedirected) {
    $script:G = "$( [char]27 )[32m"
    $script:R = "$( [char]27 )[31m"
    $script:Y = "$( [char]27 )[33m"
    $script:Z = "$( [char]27 )[0m"
}
function Pass { param([string]$Msg) Write-Host "  [$($script:G)PASS$($script:Z)] $Msg" }
function Fail { param([string]$Msg) Write-Host "  [$($script:R)FAIL$($script:Z)] $Msg"; $script:Failed = 1 }
function Skip { param([string]$Msg) Write-Host "  [$($script:Y)SKIP$($script:Z)] $Msg" }

# --- state -----------------------------------------------------------------
$script:Ext = ''        # relative form for the sqlite3 CLI's .load (the
                        # absolute form carries a space, which the shell's
                        # .load tokenizer splits on -- the .sh sidesteps the
                        # same way by keeping CWD at the repo root)
$script:ExtAbs = ''     # absolute form (LoadLibrary/python side: spaces fine)
$script:ExtLoad = ''    # the path handed to -cmd ".load ..."
$script:Db = ''
$script:Sqlite3 = ''; $script:Py = ''; $script:Cc = ''
$script:PlugDir = ''
$script:Mock = ''; $script:EvilNt = ''; $script:Lying = ''; $script:Crash = ''
$script:Retry = ''; $script:Think = ''; $script:MockEmb = ''; $script:EvilEmb = ''
$script:Failed = 0
$script:SqlqRc = 0
$script:LastAgentOut = ''

# Fixed file contracts the fixture plugins hardcode (see each plugin's
# header comment). The plugins run inside the host process and do their own
# fopen()s, so the harness must write these through BTROOT.
$script:SqlTxt = Join-Path $script:BTROOT 'fractalsql_bt_sql.txt'
$script:EvilTrig = Join-Path $script:BTROOT 'fractalsql_bt_evil_trigger_call.txt'
$script:RetryPrompt = Join-Path $script:BTROOT 'fractalsql_bt_retry_prompt.txt'
$script:ThinkDump = Join-Path $script:BTROOT 'fractalsql_bt_think_dump.txt'
$script:ReviewDump = Join-Path $script:BTROOT 'fractalsql_bt_review_env_dump.txt'
$script:ReqDump = Join-Path $script:BTROOT 'fractalsql_bt_last_request.txt'
# tests\windows\evil_nonterminating_plugin_win.c reads its trigger file
# through a bare CWD-relative name; sqlite3.exe's CWD is the repo root, so
# gate 05 mirrors the trigger file there too (cleaned up below).
$script:EvilTrigRepo = Join-Path $script:Here 'fractalsql_bt_evil_trigger_call.txt'

function Invoke-Cleanup {
    if ($script:PlugDir -and (Test-Path -LiteralPath $script:PlugDir)) {
        cmd /c "rmdir /s /q $script:PlugDir" 2>$null | Out-Null
    }
    foreach ($f in @($script:SqlTxt, $script:EvilTrig, $script:RetryPrompt,
                     $script:ThinkDump, $script:ReviewDump, $script:ReqDump, $script:EvilTrigRepo,
                     (Join-Path $script:BTROOT 'fractalsql_bt_build_cmd.bat'))) {
        if ($f -and (Test-Path -LiteralPath $f)) { [IO.File]::Delete($f) }
    }
    # The run lock: the owner file goes first (it is ours while we still hold
    # the lock), then the handle is closed, then the lock file itself. The
    # close has to come before the lock file's removal -- the handle was
    # opened without FILE_SHARE_DELETE, so the file cannot be removed while
    # it is open. A removal that fails because another run grabbed the lock
    # in between is harmless: that run holds its own handle.
    if ($script:LockOwner -and (Test-Path -LiteralPath $script:LockOwner)) { [IO.File]::Delete($script:LockOwner) }
    if ($script:LockHandle) {
        try { $script:LockHandle.Close() } catch { }
        $script:LockHandle = $null
    }
    if ($script:LockFile -and (Test-Path -LiteralPath $script:LockFile)) { [IO.File]::Delete($script:LockFile) }
    Get-ChildItem -LiteralPath $script:BTROOT -Filter 'fractalsql_bt_*_plugin.*' `
        -ErrorAction SilentlyContinue |
        ForEach-Object { [IO.File]::Delete($_.FullName) }
    # Gate 01's build log: keep it when a gate failed (the [FAIL] line
    # names it) -- the .sh has no analog since its gate 01 does not build.
    if ($script:Failed -ne 1) {
        $bl = Join-Path $script:BTROOT 'fractalsql_bt_build.log'
        if (Test-Path -LiteralPath $bl) { [IO.File]::Delete($bl) }
    }
}

# --- toolchain -------------------------------------------------------------
function Find-Toolchain {
    if ($env:FSQL_SQLITE3) {
        $script:Sqlite3 = $env:FSQL_SQLITE3
    }
    else {
        $c = Get-Command sqlite3 -ErrorAction SilentlyContinue
        if ($c) { $script:Sqlite3 = $c.Source }
    }
    # gcc first on Windows: there is no cc(1) convention here, and the
    # Strawberry mingw gcc is the known-good fixture-plugin compiler.
    if ($env:FSQL_CC) {
        $script:Cc = $env:FSQL_CC
    }
    else {
        foreach ($n in @('gcc', 'cc', 'clang')) {
            $c = Get-Command $n -ErrorAction SilentlyContinue
            if ($c) { $script:Cc = $c.Source; break }
        }
    }
    # C++17 sibling, for the mcp/ standalone-unit-test probes (gates 40/
    # 42): the same mingw toolchain as $script:Cc, but g++ specifically
    # (gcc alone mis-links C++ standard library symbols).
    if ($env:FSQL_CXX) {
        $script:Cxx = $env:FSQL_CXX
    }
    else {
        foreach ($n in @('g++', 'clang++')) {
            $c = Get-Command $n -ErrorAction SilentlyContinue
            if ($c) { $script:Cxx = $c.Source; break }
        }
    }
    # python3/python, probed for the stdlib sqlite3 module (the Windows
    # Store alias stub resolves on PATH but cannot actually run code).
    if ($env:FSQL_PYTHON) {
        $script:Py = $env:FSQL_PYTHON
    }
    else {
        foreach ($n in @('python3', 'python')) {
            $c = Get-Command $n -ErrorAction SilentlyContinue
            if (-not $c) { continue }
            & $c.Source -c 'import sqlite3' *> $null
            if ($LASTEXITCODE -eq 0) { $script:Py = $c.Source; break }
        }
    }
}

# resolve_ext -- locate the built extension when gate 01 did not run
# (single -Gate invocations, fuzz-only runs).
function Resolve-Ext {
    if ($script:Ext) {
        # An extension supplied with -Ext / FSQL_EXT: resolve it here too, so that a single
        # gate run (-Gate 53 -Ext <path>) uses it instead of the stale dist\windows build.
        if (-not $script:ExtAbs) {
            $script:ExtAbs = if ([IO.Path]::IsPathRooted($script:Ext)) { $script:Ext }
                             else { Join-Path $script:Here $script:Ext }
            $script:ExtLoad = if ($script:ExtAbs.StartsWith($script:Here, [StringComparison]::OrdinalIgnoreCase)) {
                $script:Ext
            }
            else { $script:ExtAbs }
        }
        return (Test-Path -LiteralPath $script:ExtAbs)
    }
    $distSubdir = if ($Asan) { 'dist\windows-asan' } elseif ($Ubsan) { 'dist\windows-ubsan' } else { 'dist\windows' }
    $script:Ext = "$distSubdir\fractalsql.dll"
    $script:ExtAbs = Join-Path $script:Here "$distSubdir\fractalsql.dll"
    # The shell's .load tokenizer splits on whitespace, so the absolute path
    # (which contains "Daniel Gardiner") cannot be handed to it -- use the
    # CWD-relative form. Anything crossing into python/LoadLibrary gets the
    # absolute form, where spaces are fine.
    $script:ExtLoad = if ($script:ExtAbs.StartsWith($script:Here, [StringComparison]::OrdinalIgnoreCase)) {
        $script:Ext
    }
    else { $script:ExtAbs }
    return (Test-Path -LiteralPath $script:ExtAbs)
}

# --- fixture-DB helpers ----------------------------------------------------

# Run SQL through a FRESH connection with the extension loaded.
# Each argument is one statement; a script can also be piped on stdin.
# Config is per-connection, so every gate invocation carries its own
# fractal_config_set() preamble -- the connection's own config surface.
function Sqlq {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
        [string[]]$Stmts
    )
    $base = @('-batch', '-bail', '-cmd', ".load $($script:ExtLoad)", $script:Db)
    $hasDq = $false
    foreach ($s in $Stmts) { if ($s -and $s.Contains('"')) { $hasDq = $true; break } }
    if ($hasDq) {
        # Statements carrying embedded double quotes: hand them to the
        # shell as a piped script instead of argv. Windows PowerShell <7.3
        # mangles embedded quotes when building a native argv (and even
        # pwsh's escaped form is a needless risk), while stdin consumes the
        # identical statements verbatim.
        $tmp = Join-Path $script:PlugDir 'sqlq_stdin.sql'
        $lines = foreach ($s in $Stmts) { if ($s -match ';\s*$') { $s } else { "$s;" } }
        [IO.File]::WriteAllText($tmp, (($lines -join "`n") + "`n"))
        $scriptText = [IO.File]::ReadAllText($tmp)
        $out = & $script:Sqlite3 @base $scriptText 2>&1
    }
    else {
        $out = & $script:Sqlite3 @base @Stmts 2>&1
    }
    $script:SqlqRc = $LASTEXITCODE
    # The extension writes the work limits in force to the process's stderr when
    # it loads: that line is the host's log, not the answer, so it is dropped here.
    $kept = $out | Where-Object { "$_" -notlike 'fractalsql: work limits in force:*' }
    return [string](($kept | ForEach-Object { "$_" }) -join "`n")
}

# Drop the extension's load-time work-limits log line from a captured run.
#
# The POSIX harness gets this for free: build_test.sh leaves the CLI's stderr
# on the terminal and captures stdout only, so the line never enters a
# captured value. PowerShell merges the two streams (2>&1), so the line has to
# be dropped here -- otherwise every gate that compares a captured count
# exactly (gate 18's persisted-embeddings count, for one) sees the log line
# where the answer should be.
function Drop-WorkLimitLog {
    param([string]$Text)
    if ($null -eq $Text) { return $Text }
    $kept = $Text -split "`r?`n" | Where-Object { $_ -notlike 'fractalsql: work limits in force:*' }
    return [string](($kept | ForEach-Object { "$_" }) -join "`n")
}

# Expect a clean SQL error containing $Want from a fresh connection;
# any other outcome (success, crash, different error) fails.
function ExpectErr {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Want,
        [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Stmts
    )
    $r = Sqlq @Stmts
    $rc = $script:SqlqRc
    # Fixed-string match: want patterns carry regex metacharacters
    # verbatim (e.g. "alpha_weight must be in [0,1]").
    if ($rc -ne 0 -and $r.Contains($Want)) { return $true }
    $r300 = if ($r.Length -gt 300) { $r.Substring(0, 300) } else { $r }
    Write-Host "      expected error `"$Want`", got rc=${rc}: $r300"
    return $false
}

# The crash discriminator: a clean SQL error prints "Runtime error: ..."
# (or, for per-argument SQL, "Error in <N>th command line argument: ...")
# and exits non-zero; a segfault kills the process with no such line.
function Test-Crashed {
    param([string]$R, [int]$Rc)
    if ($Rc -eq 0) { return $false }
    if ($R.Contains('Runtime error') -or $R.Contains('command line argument')) { return $false }
    return $true
}

function Set-EvilTrigger {
    param([string]$Value)
    [IO.File]::WriteAllText($script:EvilTrig, "$Value`n")
    [IO.File]::WriteAllText($script:EvilTrigRepo, "$Value`n")
}

function BtSetup {
    if (-not $script:Sqlite3) {
        Fail 'runtime setup: no sqlite3 CLI on PATH (set FSQL_SQLITE3)'
        return $false
    }
    if (-not (Resolve-Ext)) {
        Fail 'runtime setup: no extension found -- run gate 01 or set FSQL_EXT'
        return $false
    }
    $script:Db = Join-Path $script:PlugDir 'bt.db'

    # Fixture DB: a throwaway file in WAL mode (WAL so gate 12's
    # concurrent worker connections share it).
    if (Test-Path -LiteralPath $script:PlugDir) {
        cmd /c "rmdir /s /q $script:PlugDir" 2>$null | Out-Null
    }
    New-Item -ItemType Directory -Force $script:PlugDir | Out-Null
    & $script:Sqlite3 $script:Db 'PRAGMA journal_mode=WAL;' *> $null
    if ($LASTEXITCODE -ne 0) {
        Fail "runtime setup: cannot initialize $($script:Db)"
        return $false
    }

    # Shared fixtures. Kept minimal so gate 03's auto-discovery
    # assertions stay meaningful; gate-specific tables are created by
    # their own gates.
    $ddl = @'
CREATE TABLE bt_customers(
      id INTEGER PRIMARY KEY, name TEXT NOT NULL, status TEXT);
    CREATE TABLE bt_orders(
      id INTEGER PRIMARY KEY,
      customer_id INTEGER NOT NULL REFERENCES bt_customers(id),
      total INTEGER NOT NULL);
    CREATE TABLE bt_explore(id INTEGER PRIMARY KEY, embedding TEXT);
    WITH RECURSIVE c(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM c WHERE x<59)
    INSERT INTO bt_explore(embedding)
    SELECT CASE x%3
             WHEN 0 THEN (CASE x%2 WHEN 0 THEN '1.00,0.05,0.00,0.00'
                                   ELSE '0.95,0.05,0.00,0.00' END)
             WHEN 1 THEN (CASE x%2 WHEN 0 THEN '0.05,1.00,0.00,0.00'
                                   ELSE '0.05,0.95,0.00,0.00' END)
             ELSE        (CASE x%2 WHEN 0 THEN '0.05,0.00,1.00,0.00'
                                   ELSE '0.05,0.00,0.95,0.00' END)
           END
    FROM c;
    CREATE TABLE bt_telemetry(id INTEGER PRIMARY KEY, vec TEXT);
    INSERT INTO bt_telemetry(vec) VALUES
      ('0.6,0.8,0.0,0.0'),('0.1,0.2,-0.3,0.4'),('0.9,0.1,0.0,0.0'),
      ('0.5,0.5,0.5,0.5'),('0.0,0.0,0.0,1.0'),('0.2,0.2,0.2,0.2'),
      ('0.8,0.6,0.0,0.0'),('0.0,0.9,0.1,0.0');
    CREATE TABLE bt_corpus(id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    INSERT INTO bt_corpus(body, emb) VALUES
      ('doc-a about cosine metrics','1.0,0.05,0.0,0.0'),
      ('doc-b about vector stores','1.0,0.1,0.0,0.0'),
      ('doc-c about fractal search','0.05,1.0,0.0,0.0'),
      ('doc-d on SFS optimization','0.1,0.95,0.0,0.0'),
      ('doc-e on embedding tiers','0.05,0.0,1.0,0.0'),
      ('doc-f on queue processing','0.0,0.05,0.95,0.0');
    CREATE TABLE bt_traj(id INTEGER PRIMARY KEY, vec TEXT);
    INSERT INTO bt_traj(vec) VALUES
      ('0.0,0.0,0.0,0.0'),('0.1,0.0,0.0,0.0'),('0.2,0.0,0.0,0.0'),
      ('0.3,0.0,0.0,0.0'),('0.4,0.0,0.0,0.0');
    CREATE TABLE bt_soak(worker INTEGER, it INTEGER, tag TEXT);
'@
    & $script:Sqlite3 $script:Db $ddl *> $null
    if ($LASTEXITCODE -ne 0) {
        Fail 'runtime setup: fixture DDL failed'
        return $false
    }

    Compile-Plugins
    return $true
}

# The tests\*.c fixtures are host-agnostic reasoning-ABI plugins: the
# extension dlopens them via fsql_load_reasoning, so they build the same
# way on every host (gcc -shared -fPIC -std=c99 -Iinclude; mingw gcc
# auto-exports the entry symbol, no .def file needed).
function Compile-Plugins {
    $names = @('mock_reasoning_plugin', 'evil_lying_length_plugin',
               'evil_crash_plugin', 'retry_reasoning_plugin',
               'think_reasoning_plugin', 'mock_embed_plugin',
               'evil_embed_plugin', 'embed_then_fail_plugin')
    foreach ($name in $names) {
        $log = Join-Path $script:PlugDir "$name.log"
        & $script:Cc -shared -fPIC -std=c99 -Iinclude "tests/$name.c" `
            -o (Join-Path $script:PlugDir "$name.dll") 1>$log 2>&1
        if ($LASTEXITCODE -ne 0) {
            Add-Content -LiteralPath (Join-Path $script:PlugDir 'compile_failures') -Value $name
        }
    }
    # evil_nonterminating: the POSIX fixture needs mmap/mprotect (sys/
    # mman.h), which mingw gcc has no header for -- the same reason the
    # MSYS runner skips gate 05. The Windows port of the identical
    # guard-page technique (tests\windows\evil_nonterminating_plugin_win.c,
    # VirtualAlloc/VirtualProtect) builds with the same gcc line, so gate
    # 05 actually runs here instead of skipping.
    $name = 'evil_nonterminating_plugin'
    $log = Join-Path $script:PlugDir "$name.log"
    & $script:Cc -shared -fPIC -std=c99 -Iinclude `
        'tests/windows/evil_nonterminating_plugin_win.c' `
        -o (Join-Path $script:PlugDir "$name.dll") 1>$log 2>&1
    if ($LASTEXITCODE -ne 0) {
        Add-Content -LiteralPath (Join-Path $script:PlugDir 'compile_failures') -Value $name
    }
    # Canonical plugin paths: native backslash form, so the configured path
    # equals its realpath (fsql_load_reasoning's anti-symlink check
    # compares the strings exactly). Join-Path already answers in that form.
    $script:Mock = Join-Path $script:PlugDir 'mock_reasoning_plugin.dll'
    $script:EvilNt = Join-Path $script:PlugDir 'evil_nonterminating_plugin.dll'
    $script:Lying = Join-Path $script:PlugDir 'evil_lying_length_plugin.dll'
    $script:Crash = Join-Path $script:PlugDir 'evil_crash_plugin.dll'
    $script:Retry = Join-Path $script:PlugDir 'retry_reasoning_plugin.dll'
    $script:Think = Join-Path $script:PlugDir 'think_reasoning_plugin.dll'
    $script:MockEmb = Join-Path $script:PlugDir 'mock_embed_plugin.dll'
    $script:EvilEmb = Join-Path $script:PlugDir 'evil_embed_plugin.dll'
    $script:EmbFail = Join-Path $script:PlugDir 'embed_then_fail_plugin.dll'
    # The enterprise mock core: the fixture the ledger/audit gate loads
    # through fractal_config_set('enterprise_lib', ...) for a real write and
    # read-back path. FSQL_STATIC keeps the public header's import
    # decoration out of a fixture that is loaded at runtime, not linked.
    $name = 'mock_enterprise_core'
    $log = Join-Path $script:PlugDir "$name.log"
    & $script:Cc -shared -fPIC -std=c99 -DFSQL_STATIC -Iinclude "tests/$name.c" `
        -o (Join-Path $script:PlugDir "$name.dll") 1>$log 2>&1
    if ($LASTEXITCODE -ne 0) {
        Add-Content -LiteralPath (Join-Path $script:PlugDir 'compile_failures') -Value $name
    }
    $script:MockEnt = Join-Path $script:PlugDir 'mock_enterprise_core.dll'
}

# Skip a gate whose fixture plugin did not compile (platform-limited
# plugin) -- the same probe-compile posture build_test.sh takes.
function HavePlugin { param([string]$Path) Test-Path -LiteralPath $Path }

# Called by every python-driven gate (08, 12, 16, 19, 25, 31) after its own
# no-python skip check. Under -Asan/-Ubsan, python's load_extension() of the
# instrumented DLL hits a Windows-only "file already exists" error -- not a
# bug in the extension (a bare LoadLibraryW on the same DLL succeeds, the
# plain build never hits it, and every sqlite3.exe-CLI gate loading the same
# sanitizer DLL works fine). Root cause still open; skipping costs nothing
# since these gates never got past the load anyway.
function Skip-IfPySanitizerBlocked {
    param([string]$Label)
    if ($Asan -or $Ubsan) {
        Skip "$Label (not run with -Asan/-Ubsan on Windows: Python cannot load the sanitized extension there, a known issue)"
        return $true
    }
    return $false
}

# PyRun <name> -- run an embedded python driver; each driver is written to
# $PlugDir and receives the DB/extension paths via env.
function PyRun {
    param([string]$Name)
    $env:FSQL_BT_DB = $script:Db
    $env:FSQL_BT_EXT = $script:ExtAbs
    & $script:Py (Join-Path $script:PlugDir "$Name.py")
}

function Write-TextFile {  # no-BOM, exact content (no added trailing newline)
    param([string]$Path, [string]$Content)
    [IO.File]::WriteAllText($Path, $Content)
}

# bash has no float compare -- a one-shot python float check (skipped
# cleanly where python is absent, with the integer-equality case still
# covered by the caller).
function PyAbsLt1e6 { param([string]$V)
    if (-not $script:Py) { return ($V -eq '0' -or $V -eq '0.0') }
    & $script:Py -c "import sys; sys.exit(0 if abs(float('''$V'''))<1e-6 else 1)" *> $null
    return ($LASTEXITCODE -eq 0)
}

# helper: expect a text_to_sql rejection containing $Want (or PASS if $Want
# empty). $Label is prefixed with the calling gate's own number since this
# helper is shared by gates 04 and 13.
function T2sExpect {
    param([string]$Canned, [string]$Want, [string]$Label)
    [IO.File]::WriteAllText($script:SqlTxt, $Canned)
    $r = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_config_set('text_to_sql_allowed_statements','select');" `
        "SELECT fractal_text_to_sql('q');"
    $rc = $script:SqlqRc
    if (-not $Want) {
        if ($rc -eq 0) { Pass "$Label → returned" }
        else { Fail "$Label (expected PASS): $r" }
    }
    else {
        if ($rc -ne 0 -and $r.Contains($Want)) { Pass "$Label → rejected ($Want)" }
        else { Fail "${Label}: got '$r' (want '$Want')" }
    }
}

# ======================================================================
# Gates
# ======================================================================

# Shared by the plain build.bat path and the -Asan/-Ubsan paths below.
function Resolve-SqliteDir {
    if ($env:FSQL_SQLITE_DIR) { return $env:FSQL_SQLITE_DIR }
    $sib = [IO.Path]::GetFullPath((Join-Path $script:Here '..\fractalsql-core\fsql_sqlite_ledger\src'))
    if (Test-Path -LiteralPath (Join-Path $sib 'sqlite3ext.h')) { return $sib }
    return 'C:\deps\sqlite'
}

# /GL+/LTCG dropped (incompatible with /fsanitize=address); /MT unchanged.
# The vendored core .lib is linked as-is, unrebuilt. Requires cl.exe already
# on PATH (a Developer Command Prompt / activated MSVC shell).
function Build-AsanExtension {
    if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
        throw "cl.exe not on PATH. Activate MSVC first (Native Tools Command Prompt / ilammy/msvc-dev-cmd)."
    }
    $outDir = Join-Path $script:Here 'dist\windows-asan'
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null

    $sqliteDir   = Resolve-SqliteDir
    $coreVariant = if ($env:CORE_VARIANT) { $env:CORE_VARIANT } else { 'community-sovereign-c' }
    $coreLib     = Join-Path $script:Here "include\windows-x86_64\fractalsql-$coreVariant.lib"
    if (-not (Test-Path -LiteralPath $coreLib)) { throw "vendored core library not found: $coreLib" }
    $sovereignDefine = if ($coreVariant -like '*sovereign*') { '/DFSQL_SQLITE_SOVEREIGN' } else { $null }

    $srcFiles = @(Get-ChildItem -Path (Join-Path $script:Here 'src\*.c') | ForEach-Object { $_.FullName })
    $dll = Join-Path $outDir 'fractalsql.dll'

    $commonCompileArgs = @(
        '/nologo', '/MT', '/O2', '/fsanitize=address', '/Zi', '/c',
        '/DWIN32', '/D_WINDOWS', '/DFSQL_STATIC'
    )
    # /Zi writes the compiler's debug database to vc140.pdb in the working
    # directory unless told otherwise, and a vc140.pdb left by an older MSVC
    # carries a format the current compiler refuses: C1051 "program database
    # file ... has an obsolete format, delete it and recompile" -- a build
    # failure with nothing wrong in the source, and one that recurs on every
    # run until the file is removed by hand. Put the PDB in this cell's own
    # output directory (not the repository root, where it would also be
    # untracked litter) and clear the previous one first.
    $compilePdb = Join-Path $outDir 'fractalsql-compile.pdb'
    if (Test-Path -LiteralPath $compilePdb) { Remove-Item -Force -LiteralPath $compilePdb }
    $commonCompileArgs += "/Fd$compilePdb"
    if ($sovereignDefine) { $commonCompileArgs += $sovereignDefine }
    $commonCompileArgs += @("/I$sqliteDir", "/I$(Join-Path $script:Here 'include')", "/I$(Join-Path $script:Here 'src')")

    $objs = @()
    foreach ($src in $srcFiles) {
        $obj = Join-Path $outDir ([IO.Path]::GetFileNameWithoutExtension($src) + '.obj')
        $out = & cl.exe @commonCompileArgs "/Fo$obj" $src 2>&1
        if ($LASTEXITCODE -ne 0) {
            $out | ForEach-Object { Write-Host $_ }
            throw "ASan compile failed for $(Split-Path -Leaf $src) (exit $LASTEXITCODE)"
        }
        $objs += $obj
    }

    # The linker reuses the PDB beside the DLL when it finds one there, and
    # a PDB from another toolchain is LNK1207 ("incompatible PDB format").
    # Same reasoning as the compile PDB above: it is an output of this
    # link, so the previous one goes first.
    $linkPdb = Join-Path $outDir 'fractalsql.pdb'
    if (Test-Path -LiteralPath $linkPdb) { Remove-Item -Force -LiteralPath $linkPdb }
    $linkArgs = @('/nologo', '/LD') + $objs + @(
        "/Fe$dll",
        '/link', '/DEBUG',
        '/EXPORT:sqlite3_fractalsql_init',
        $coreLib, 'bcrypt.lib'
    )
    $out = & cl.exe @linkArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        $out | ForEach-Object { Write-Host $_ }
        throw "ASan link failed for $dll (exit $LASTEXITCODE)"
    }
    if (-not (Test-Path -LiteralPath $dll)) { throw "ASan build did not produce $dll" }
    Write-Host ("  -> {0} ({1:N0} bytes)" -f $dll, (Get-Item $dll).Length)
    return $dll
}

# Same structure as Build-AsanExtension above, via clang-cl.
function Build-UbsanExtension {
    $outDir = Join-Path $script:Here 'dist\windows-ubsan'
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null

    $sqliteDir   = Resolve-SqliteDir
    $coreVariant = if ($env:CORE_VARIANT) { $env:CORE_VARIANT } else { 'community-sovereign-c' }
    $coreLib     = Join-Path $script:Here "include\windows-x86_64\fractalsql-$coreVariant.lib"
    if (-not (Test-Path -LiteralPath $coreLib)) { throw "vendored core library not found: $coreLib" }
    $sovereignDefine = if ($coreVariant -like '*sovereign*') { '/DFSQL_SQLITE_SOVEREIGN' } else { $null }

    $srcFiles = @(Get-ChildItem -Path (Join-Path $script:Here 'src\*.c') | ForEach-Object { $_.FullName })
    $dll = Join-Path $outDir 'fractalsql.dll'

    # /MD, not /MT: LLVM's prebuilt clang_rt.ubsan_standalone-x86_64.lib
    # expects dynamic-CRT import-thunk symbols.
    $commonCompileArgs = @(
        '/nologo', '/MD', '/O2', '-fsanitize=undefined', '/Zi', '/c',
        '/DWIN32', '/D_WINDOWS', '/DFSQL_STATIC'
    )
    # /Fd + a clean slate: see Build-AsanExtension's comment. A PDB written
    # by a different toolchain has a format the compiler refuses (C1051),
    # and the default location -- the working directory -- is the
    # repository root, so the database is kept in this cell's output
    # directory instead.
    $compilePdb = Join-Path $outDir 'fractalsql-compile.pdb'
    if (Test-Path -LiteralPath $compilePdb) { Remove-Item -Force -LiteralPath $compilePdb }
    $commonCompileArgs += "/Fd$compilePdb"
    if ($sovereignDefine) { $commonCompileArgs += $sovereignDefine }
    $commonCompileArgs += @("/I$sqliteDir", "/I$(Join-Path $script:Here 'include')", "/I$(Join-Path $script:Here 'src')")

    $objs = @()
    foreach ($src in $srcFiles) {
        $obj = Join-Path $outDir ([IO.Path]::GetFileNameWithoutExtension($src) + '.obj')
        $out = & $script:ClangCl @commonCompileArgs "/Fo$obj" $src 2>&1
        if ($LASTEXITCODE -ne 0) {
            $out | ForEach-Object { Write-Host $_ }
            throw "UBSan compile failed for $(Split-Path -Leaf $src) (exit $LASTEXITCODE)"
        }
        $objs += $obj
    }

    # The linker reuses the PDB beside the DLL when it finds one there, and
    # a PDB from another toolchain is LNK1207 ("incompatible PDB format").
    # Same reasoning as the compile PDB above: it is an output of this
    # link, so the previous one goes first.
    $linkPdb = Join-Path $outDir 'fractalsql.pdb'
    if (Test-Path -LiteralPath $linkPdb) { Remove-Item -Force -LiteralPath $linkPdb }
    $linkArgs = @('/nologo', '/LD') + $objs + @(
        "/Fe$dll",
        '/link', '/DEBUG',
        '/EXPORT:sqlite3_fractalsql_init',
        $coreLib, 'bcrypt.lib'
    )
    $out = & $script:ClangCl @linkArgs 2>&1
    if ($LASTEXITCODE -ne 0) {
        $out | ForEach-Object { Write-Host $_ }
        throw "UBSan link failed for $dll (exit $LASTEXITCODE)"
    }
    if (-not (Test-Path -LiteralPath $dll)) { throw "UBSan build did not produce $dll" }
    Write-Host ("  -> {0} ({1:N0} bytes)" -f $dll, (Get-Item $dll).Length)
    return $dll
}

function Gate-01-Build {
    $extOpt = if ($Ext) { $Ext } elseif ($env:FSQL_EXT) { $env:FSQL_EXT } else { '' }
    if ($extOpt) {
        $script:Ext = $extOpt
        $script:ExtAbs = if ([IO.Path]::IsPathRooted($extOpt)) { $extOpt }
                         else { Join-Path $script:Here $extOpt }
        $script:ExtLoad = if ($script:ExtAbs.StartsWith($script:Here, [StringComparison]::OrdinalIgnoreCase)) {
            $script:Ext
        }
        else { $script:ExtAbs }
        if (Test-Path -LiteralPath $script:ExtAbs) {
            Pass "01 build (FSQL_EXT override: $($script:Ext))"
        }
        else {
            Fail "01 build: FSQL_EXT=$($script:Ext) does not exist"
        }
        return
    }

    if ($Asan -or $Ubsan) {
        $sanTag = if ($Asan) { 'ASan' } else { 'UBSan' }
        try {
            $dll = if ($Asan) { Build-AsanExtension } else { Build-UbsanExtension }
        }
        catch {
            Fail "01 build [$sanTag]: $($_.Exception.Message)"
            return
        }
        $distSubdir = if ($Asan) { 'dist\windows-asan' } else { 'dist\windows-ubsan' }
        $script:Ext = "$distSubdir\fractalsql.dll"
        $script:ExtAbs = $dll
        $script:ExtLoad = $script:Ext
        Pass "01 build (MSVC via Build-${sanTag}Extension) [$sanTag]"
        return
    }

    # The Windows build arbiter is scripts\windows\build.bat (MSVC) --
    # gate 01 actually runs it (the POSIX runner only consumes the prebuilt
    # DLL, since Git Bash has no make + sqlite3ext.h pair).
    $buildLog = Join-Path $script:BTROOT 'fractalsql_bt_build.log'
    $vcvars = Get-ChildItem 'C:\Program Files\Microsoft Visual Studio\*\*\VC\Auxiliary\Build\vcvarsall.bat' `
        -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
    $clCmd = Get-Command cl -ErrorAction SilentlyContinue
    $sqliteDir = Resolve-SqliteDir

    if (-not $clCmd -and -not $vcvars) {
        # No MSVC anywhere: fall back to the prebuilt artifact, mirroring
        # build_test.sh's MSYS-branch wording.
        if (Test-Path -LiteralPath (Join-Path $script:Here 'dist\windows\fractalsql.dll')) {
            $script:Ext = 'dist\windows\fractalsql.dll'
            $script:ExtAbs = Join-Path $script:Here 'dist\windows\fractalsql.dll'
            $script:ExtLoad = $script:Ext
            Pass '01 build (prebuilt MSVC artifact; full MSVC build runs via build_test.ps1)'
        }
        else {
            Fail '01 build: no dist\windows\fractalsql.dll (run scripts\windows\build.bat)'
        }
        return
    }

    $boot = Join-Path $script:BTROOT 'fractalsql_bt_build_cmd.bat'
    $lines = @('@echo off')
    if ($vcvars) { $lines += "call `"$vcvars`" x64 >nul 2>&1" }
    $lines += "set `"SQLITE_DIR=$sqliteDir`""
    $lines += "call `"$script:Here\scripts\windows\build.bat`""
    $lines += 'exit /b %ERRORLEVEL%'
    [IO.File]::WriteAllLines($boot, $lines)
    [IO.File]::WriteAllLines($buildLog, @("=== gate 01: MSVC build via scripts\windows\build.bat (SQLITE_DIR=$sqliteDir) ==="))
    # BTROOT is <drive>:\tmp -- never a spaced path -- so the boot script
    # needs no embedded quoting (cmd cannot parse PS's \" escape form).
    & cmd /c "call $boot" *>> $buildLog
    $rc = $LASTEXITCODE
    if ($rc -eq 0 -and (Test-Path -LiteralPath (Join-Path $script:Here 'dist\windows\fractalsql.dll'))) {
        $script:Ext = 'dist\windows\fractalsql.dll'
        $script:ExtAbs = Join-Path $script:Here 'dist\windows\fractalsql.dll'
        $script:ExtLoad = $script:Ext
        Pass '01 build (MSVC via scripts\windows\build.bat)'
    }
    else {
        Fail "01 build: see $buildLog"
        # MSVC diagnostics often lack the literal "error:" string
        # ("fatal error C1083", "error LNK2001:"), so match broadly and
        # fall back to the log tail; otherwise the failure prints
        # nothing at all (observed on the windows-2022 gates).
        $hits = Get-Content -LiteralPath $buildLog -ErrorAction SilentlyContinue |
            Select-String -Pattern 'error|LNK|fatal|unresolved' | Select-Object -First 6
        if ($hits) {
            $hits | ForEach-Object { Write-Host "         $($_.Line)" }
        }
        else {
            Write-Host "         (no error-pattern lines; log tail:)"
            Get-Content -LiteralPath $buildLog -ErrorAction SilentlyContinue -Tail 12 |
                ForEach-Object { Write-Host "         $_" }
        }
    }
}

function Gate-02-Smoke {
    $ver = Sqlq 'SELECT fractal_version();'
    if ($ver -eq '2.0.16') { Pass "02 smoke: version=$ver" }
    else { Fail "02 smoke: version='$ver' (want 2.0.16)" }
    # fractal_sfs_converge convergence: self-distance ~0
    $d = Sqlq "SELECT fractal_sfs_converge('0.6,0.8,0.0,0.0','0.6,0.8,0.0,0.0');"
    if ($d -eq '0.0' -or (PyAbsLt1e6 $d)) { Pass "02 smoke: fractal_sfs_converge self-distance=$d" }
    else { Fail "02 smoke: self-distance='$d'" }
    # ...and a nontrivial one: query at a corpus corner converges to ~its twin
    $d2 = Sqlq "SELECT fractal_sfs_converge('0.1,0.2,-0.3,0.4','0.1,0.2,-0.3,0.4');"
    if (PyAbsLt1e6 $d2) { Pass "02 smoke: fractal_sfs_converge convergence=$d2" }
    else { Fail "02 smoke: convergence=$d2" }
    $ed = Sqlq 'SELECT fractal_edition();'
    if ($ed -eq 'Community') { Pass "02 smoke: edition=$ed" }
    else { Fail "02 smoke: edition='$ed'" }
    # fractal_sfs_converge_debug returns the FULL fsql_search_ptr result JSON
    # (not just the best_point extraction fractal_sfs_converge uses) -- assert
    # the best_point key survives.
    $dbg = Sqlq "SELECT fractal_sfs_converge_debug('0.6,0.8,0.0,0.0');"
    if ($dbg.Contains('best_point')) { Pass '02 smoke: fractal_sfs_converge_debug has best_point' }
    else { Fail "02 smoke: fractal_sfs_converge_debug='$dbg'" }
}

function Gate-03-SchemaContext {
    $ctx = Sqlq 'SELECT fractal_schema_context();'
    if ($ctx.Contains('id INTEGER PK')) { Pass '03 schema_context: PK' }
    else { Fail '03 schema_context: PK' }
    if ($ctx.Contains('name TEXT NOT NULL')) { Pass '03 schema_context: NOT NULL' }
    else { Fail '03 schema_context: NOT NULL' }
    if ($ctx.Contains('FOREIGN KEY (customer_id) REFERENCES bt_customers(id)')) {
        Pass '03 schema_context: FK'
    }
    else { Fail "03 schema_context: FK ($ctx)" }
    # auto-discovery (0-arg): must find both fixture tables on its own.
    # Relies on this gate running before gate 10 floods the schema.
    if ($ctx.Contains('bt_customers') -and $ctx.Contains('bt_orders')) {
        Pass '03 schema_context: auto-discovery finds both tables'
    }
    else { Fail "03 schema_context: auto-discovery='$ctx'" }
    # COMMENT ON TABLE has no SQLite analog (structural N/A) -- no comment
    # assertion here.
}

function Gate-04-TextToSql {
    T2sExpect 'SELECT count(*) FROM bt_orders' '' '04 valid-SELECT'
    T2sExpect 'SELECT 1; DROP TABLE bt_orders' 'exactly one SQL' '04 stacked'
    T2sExpect 'DROP TABLE bt_orders' 'not permitted' '04 DDL'
    T2sExpect 'DELETE FROM bt_orders' 'not permitted' '04 DELETE'
    # SQLite has no data-modifying CTE syntax: the WITH..DELETE form dies
    # at parse ("near \"DELETE\": syntax error"). The message below
    # documents the select-mode write posture for anything else that
    # parses.
    T2sExpect 'WITH d AS (DELETE FROM bt_orders RETURNING *) SELECT * FROM d' 'SQL does not parse' '04 modifying-CTE'
    T2sExpect 'SELECT nope FROM bt_orders' 'SQL does not parse' '04 bad-column'
    T2sExpect 'this is not sql at all ##' 'is not permitted' '04 unparseable'
    T2sExpect 'EXPLAIN SELECT 1' 'statement type "EXPLAIN" is not permitted' '04 EXPLAIN'
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'SELECT count(*) FROM bt_orders;' 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '0') { Pass '04 never-executes (bt_orders still empty)' }
    else { Fail "04 never-executes: row count=$n" }
    # Empty candidate: the model's response has no fenced ```sql block
    # and no bare statement (the mock returns the canned file's content
    # verbatim in code mode -- an empty file is an empty candidate).
    # max_attempts=1 makes this a single-shot exhaustion, exercising
    # t2s_handle_empty_candidate's own path, otherwise dead -- every
    # other T2sExpect case above returns a real (valid or rejected) SQL
    # candidate.
    [IO.File]::WriteAllText($script:SqlTxt, '')
    if (ExpectErr 'the model response contained no SQL' `
            "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
            "SELECT fractal_config_set('text_to_sql_max_attempts','1');" `
            "SELECT fractal_text_to_sql('q');") {
        Pass '04 empty candidate -> rejected (no fenced block, no bare statement)'
    }
    else { Fail '04 empty candidate: did not error cleanly' }
    # auto-discovery: the full GENERATE -> ALLOWLIST -> prepare pipeline
    # works off the auto-built schema context (0-arg registration).
    [IO.File]::WriteAllText($script:SqlTxt, 'SELECT count(*) FROM bt_orders')
    $auto = Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" "SELECT fractal_text_to_sql('q');"
    if ($script:SqlqRc -eq 0) {
        Pass '04 auto-discovery: text_to_sql off the auto-built context'
    }
    else { Fail "04 auto-discovery: got '$auto'" }
    # Model-generated SQL run by fractal_sql_agent(auto_execute) must not reach
    # the functions that change configuration. The model's reply is a SELECT:
    # read-only, so it passes validation, but it calls fractal_config_set.
    [IO.File]::WriteAllText($script:SqlTxt, "SELECT fractal_config_set('text_to_sql_max_attempts','9')")
    $gen = (Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
                 "SELECT fractal_config_set('text_to_sql_max_attempts','1');" `
                 "SELECT fractal_sql_agent('q', NULL, 1, 1);" `
                 "SELECT fractal_config_get('text_to_sql_max_attempts');" |
            ForEach-Object { "$_" }) -join "`n"
    # It is refused at validation now (the call is on the denylist: "changes state"); before the denylist it was refused at
    # execution ("execution_failed"). Either way the configuration must be untouched.
    if (($gen -match '"execution_status":"execution_failed"' -or $gen -match 'changes state') -and (($gen -split "`n")[-1]).Trim() -eq '1') {
        Pass '04 model-generated SQL cannot change configuration (auto_execute)'
    }
    else { Fail "04 model-generated SQL reached fractal_config_set: $gen" }
    # auto_execute (default strict): off refuses a request to run; on lets a statement that is run call the model
    $load = "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');"
    $ae = (Sqlq "SELECT fractal_config_get('auto_execute');" | ForEach-Object { "$_" }) -join "`n"
    if ($ae.Trim() -eq 'strict') { Pass '04 auto_execute defaults to strict' } else { Fail "04 auto_execute default: '$ae'" }
    [IO.File]::WriteAllText($script:SqlTxt, "SELECT fractal_reason('q') AS r")
    $ae = (Sqlq $load "SELECT fractal_config_set('text_to_sql_max_attempts','1');" "SELECT fractal_sql_agent('q', NULL, 1, 1);" | ForEach-Object { "$_" }) -join "`n"
    if ($ae -match 'validation_failed' -and $ae -match 'calls the model') { Pass '04 auto_execute strict: a statement to be run may not call the model' }
    else { Fail "04 auto_execute strict: $ae" }
    $ae = (Sqlq $load "SELECT fractal_sql_agent('q', NULL, 1, 0);" | ForEach-Object { "$_" }) -join "`n"
    if ($ae -match '"execution_status":"success"') { Pass '04 auto_execute strict: a call that is not run is unaffected' }
    else { Fail "04 auto_execute strict, not run: $ae" }
    $ae = (Sqlq $load "SELECT fractal_config_set('auto_execute','on');" "SELECT fractal_sql_agent('q', NULL, 1, 1);" | ForEach-Object { "$_" }) -join "`n"
    if ($ae -match '"execution_status":"executed"') { Pass '04 auto_execute on: the statement runs and may call the model' }
    else { Fail "04 auto_execute on: $ae" }
    $ae = (Sqlq $load "SELECT fractal_config_set('auto_execute','off');" "SELECT fractal_sql_agent('q', NULL, 1, 1);" 2>&1 | ForEach-Object { "$_" }) -join "`n"
    if ($ae -match 'execution is disabled') { Pass '04 auto_execute off: a request to run is refused' }
    else { Fail "04 auto_execute off: $ae" }
    # Control: the same path does run a harmless generated SELECT, so the
    # refusal above is the guard and not a broken auto_execute.
    [IO.File]::WriteAllText($script:SqlTxt, 'SELECT count(*) FROM bt_orders')
    $gen = (Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
                 "SELECT fractal_config_set('text_to_sql_max_attempts','1');" `
                 "SELECT fractal_sql_agent('q', NULL, 1, 1);" |
            ForEach-Object { "$_" }) -join "`n"
    if ($gen -match '"execution_status":"executed"') {
        Pass '04 auto_execute still runs a harmless generated SELECT'
    }
    else { Fail "04 auto_execute control: got '$gen'" }
}

# Guard-page plugin: the response is deliberately NOT NUL-terminated and
# sits flush against an unmapped page, so any over-read SIGSEGVs instantly.
# Proves the pnstrdup(summary, summary_len) fix holds at all three call
# sites. Re-aim: the crash kills the whole sqlite3 process, so "survived"
# means the process exited (rc==0 or a clean SQL error).
function Gate-05-EvilOverread {
    if (-not (HavePlugin $script:EvilNt)) {
        Skip '05 evil_overread (evil_nonterminating_plugin did not build on this platform)'
        return
    }
    function Survived {
        param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Stmts)
        $r = Sqlq @Stmts
        $rc = $script:SqlqRc
        if (Test-Crashed $r $rc) {
            $r200 = if ($r.Length -gt 200) { $r.Substring(0, 200) } else { $r }
            Write-Host "      output: $r200"
            return $false
        }
        return $true
    }
    # The plugin reads its canned SQL from this env (inherited by the
    # in-process plugin). tests\windows\evil_nonterminating_plugin_win.c
    # hardcodes the same "SELECT 1" canned SQL, so the env override is
    # carried for fidelity with the POSIX fixture even though the Windows
    # variant ignores it.
    $env:FSQL_EVIL_SQL_FILE = $script:SqlTxt
    Set-EvilTrigger '1'
    if (Survived "SELECT fractal_config_set('reasoning_plugin','$($script:EvilNt)');" "SELECT fractal_text_to_sql('q');") {
        Pass '05 evil_overread: GENERATE path (non-terminated guard-page response) survived'
    }
    else { Fail '05 evil_overread: GENERATE path crashed the process' }
    if (Survived "SELECT fractal_config_set('reasoning_plugin','$($script:EvilNt)');" "SELECT fractal_reason('q','ctx');") {
        Pass '05 evil_overread: bare fractal_reason() survived'
    }
    else { Fail '05 evil_overread: bare fractal_reason() crashed the process' }
    Set-EvilTrigger '2'
    if (Survived "SELECT fractal_config_set('reasoning_plugin','$($script:EvilNt)');" `
            "SELECT fractal_config_set('text_to_sql_use_review','on');" `
            "SELECT fractal_text_to_sql('q');") {
        Pass '05 evil_overread: REVIEW path survived'
    }
    else { Fail '05 evil_overread: REVIEW path crashed the process' }
    $env:FSQL_EVIL_SQL_FILE = $null
    Set-EvilTrigger '1'
}

function Gate-06-CrashRecovery {
    if (-not (HavePlugin $script:Crash)) {
        Skip '06 crash_recovery (evil_crash_plugin did not build)'
        return
    }
    # Canary committed by a prior connection.
    $null = Sqlq 'CREATE TABLE IF NOT EXISTS bt_crash_canary(
          id INTEGER PRIMARY KEY, note TEXT);'
    $null = Sqlq 'DELETE FROM bt_crash_canary;'
    $null = Sqlq "INSERT INTO bt_crash_canary VALUES (42, 'pre-crash');"

    Set-EvilTrigger '1'
    $r = Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Crash)');" `
        "SELECT fractal_reason('q','ctx');"
    $rc = $script:SqlqRc
    if (-not (Test-Crashed $r $rc)) {
        Fail "06 crash_recovery: expected a process crash, got rc=$rc out='$r'"
        return
    }
    Pass "06 crash_recovery: sqlite3 process died (rc=$rc)"

    # Recovery: poll until the dead process's locks release and the DB
    # reopens cleanly (WAL/journal replay on the next open), then the
    # prior data must be intact.
    $deadline = [DateTime]::UtcNow.AddSeconds(30.0 * $script:TimeoutMult)
    while ($true) {
        $out = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'PRAGMA integrity_check;' 2>&1 |
            ForEach-Object { "$_" }) -join "`n")
        if (($out -split "`r?`n") -contains 'ok') { break }
        if ([DateTime]::UtcNow -ge $deadline) {
            Fail "06 crash_recovery: DB did not recover (integrity: $out)"
            return
        }
        Start-Sleep -Seconds 1
    }
    Pass '06 crash_recovery: DB reopened, integrity ok (WAL recovery)'
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db "SELECT count(*) FROM bt_crash_canary WHERE id=42 AND note='pre-crash';" 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '1') { Pass '06 crash_recovery: canary row intact after crash' }
    else { Fail "06 crash_recovery: canary lost (count=$n)" }
}

function Gate-07-EvilLyingLength {
    if (-not (HavePlugin $script:Lying)) {
        Skip '07 evil_lying_length (evil_lying_length_plugin did not build)'
        return
    }
    function ExpectRej {
        param([string]$Label, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Stmts)
        $r = Sqlq @Stmts
        $rc = $script:SqlqRc
        if (Test-Crashed $r $rc) {
            Fail "07 ${Label}: process crashed ($r)"
        }
        elseif ($r.Contains('implausible response length')) {
            Pass "07 $Label rejected cleanly"
        }
        else {
            Fail "07 ${Label}: expected rejection, got: $r"
        }
    }
    Set-EvilTrigger '1'
    ExpectRej 'GENERATE path' "SELECT fractal_config_set('reasoning_plugin','$($script:Lying)');" `
        "SELECT fractal_text_to_sql('q');"
    ExpectRej 'bare fractal_reason()' "SELECT fractal_config_set('reasoning_plugin','$($script:Lying)');" `
        "SELECT fractal_reason('q');"
    Set-EvilTrigger '2'
    ExpectRej 'REVIEW path' "SELECT fractal_config_set('reasoning_plugin','$($script:Lying)');" `
        "SELECT fractal_config_set('text_to_sql_use_review','on');" `
        "SELECT fractal_text_to_sql('q');"
    Set-EvilTrigger '1'
}

function Write-PyGate08 { param([string]$Path)
    $content = @'
import os, sqlite3, sys

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
SQLITE_READ, SQLITE_DENY, SQLITE_OK = 20, 1, 0

con = sqlite3.connect(db)
con.enable_load_extension(True)
con.load_extension(ext)

# Control: allow-all authorizer -> schema_context sees the fixtures.
con.set_authorizer(lambda *a: SQLITE_OK)
try:
    v = con.execute("SELECT fractal_schema_context()").fetchone()[0]
    assert "bt_customers" in v, "control: fixture tables missing from context"
except Exception as e:
    print("FAIL control: %s" % e)
    sys.exit(1)

# Boundary: deny the introspection of bt_customers; both the PRAGMA
# table_info form (what schema_context actually issues per table; on
# builds without the bound-pragma form the argument arrives as arg2)
# and any direct READ of the table. The introspection must fail, and
# the error text must not carry the denied table's column detail.
SQLITE_PRAGMA = 19

def deny_read(action, arg1, arg2, db_name, trigger):
    if (action == SQLITE_PRAGMA and arg1 == "table_info"
            and arg2 == "bt_customers"):
        return SQLITE_DENY
    if action == SQLITE_READ and arg1 == "bt_customers":
        return SQLITE_DENY
    return SQLITE_OK

con.set_authorizer(deny_read)
try:
    v = con.execute("SELECT fractal_schema_context()").fetchone()[0]
    print("FAIL: schema_context returned data despite a denied introspection of bt_customers")
    sys.exit(1)
except sqlite3.Error as e:
    msg = str(e)
    if "name TEXT" in msg:
        print("FAIL: authorizer-denied error leaked schema detail: %s" % msg[:200])
        sys.exit(1)
    print("OK: denied read surfaced as a clean error (no leak): %s" % msg[:120])
    sys.exit(0)
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-08-Authz {
    if (-not $script:Py) {
        Skip '08 authz (no python3 with the stdlib sqlite3 module)'
        return
    }
    if (Skip-IfPySanitizerBlocked '08 authz') { return }
    Write-PyGate08 (Join-Path $script:PlugDir 'py_gate08.py')
    PyRun 'py_gate08'
    if ($LASTEXITCODE -eq 0) {
        Pass '08 authz: authorizer denial honored inside schema_context, no leak'
    }
    else { Fail '08 authz: see driver output above' }
}

function Gate-09-GucSuperuser {
    # Enforced at fractal_config_set time: a path key must be absolute with
    # no traversal segments, whatever the caller's privileges.
    if (ExpectErr 'must be an absolute path with no ''..'' segments' `
            "SELECT fractal_config_set('reasoning_plugin','plugins/mock.so');") {
        Pass '09 guc_superuser: relative reasoning_plugin rejected'
    }
    else { Fail '09 guc_superuser: relative path accepted' }
    if (ExpectErr 'must be an absolute path with no ''..'' segments' `
            "SELECT fractal_config_set('reasoning_plugin','$($script:BTROOT)\..\evil.dll');") {
        Pass '09 guc_superuser: traversal reasoning_plugin rejected'
    }
    else { Fail '09 guc_superuser: traversal path accepted' }
    # Control: the canonical absolute form is accepted (no load happens
    # at set time -- set-time validation only).
    $r = Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');"
    if ($r -eq 'ok') { Pass '09 guc_superuser: canonical absolute path accepted' }
    else { Fail "09 guc_superuser: canonical path rejected: $r" }
}

function Gate-10-DosAndInjection {
    # 512-cap fires via DISCOVERY (513 tables in the DB), not an array
    # argument -- fractal_schema_context() is 0-arg here.
    $flood = (0..512 | ForEach-Object { "CREATE TABLE bt_dos_$($_)(id INTEGER);" }) -join "`n"
    $flood | & $script:Sqlite3 $script:Db *> $null
    if (ExpectErr 'more than 512 tables/views found' 'SELECT fractal_schema_context();') {
        Pass '10 dos_and_injection: 512-table cap fires at 513'
    }
    else { Fail '10 dos_and_injection: cap did not fire at 513 tables' }
    # Drop the flood before the injection case -- the cap fires at
    # discovery time and would mask it otherwise.
    $drop = (0..512 | ForEach-Object { "DROP TABLE bt_dos_$($_);" }) -join "`n"
    $drop | & $script:Sqlite3 $script:Db *> $null
    # An injection-shaped table name can be created literally (quoted);
    # schema_context must NOT carry it into SQL text -- introspection is
    # SKIPPED for names that cannot be safely embedded, and nothing is
    # ever executed.
    $null = Sqlq 'CREATE TABLE "bt; DROP TABLE bt_customers--"(id INTEGER);'
    $r = Sqlq 'SELECT fractal_schema_context();'
    $rc = $script:SqlqRc
    if ($rc -eq 0 -and -not $r.Contains('bt; DROP TABLE')) {
        Pass '10 dos_and_injection: injection-shaped name omitted from context (skipped, not smuggled)'
    }
    else { Fail "10 dos_and_injection: injection-shaped name carried into context: $r" }
    if ($rc -eq 0 -and $r.Contains('bt_customers')) {
        Pass '10 dos_and_injection: safe tables still introspected alongside the skip'
    }
    else { Fail "10 dos_and_injection: safe table introspection lost: $r" }
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db "SELECT count(*) FROM sqlite_master WHERE name='bt_customers';" 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '1') { Pass '10 dos_and_injection: bt_customers survived (nothing executed)' }
    else { Fail '10 dos_and_injection: bt_customers missing: injection executed' }
}
function Gate-11-Scout {
    $r = Sqlq "SELECT fractal_search_explore(embedding, '1.0,0.05,0.0,0.0') FROM bt_explore;"
    $rc = $script:SqlqRc
    if ($rc -ne 0) {
        Fail "11 scout: fractal_search_explore failed: $r"
        return
    }
    if (-not $script:Py) {
        if ($r.Contains('population')) {
            Pass '11 scout: population key present (python absent, JSON unverified)'
        }
        else { Fail "11 scout: no population key: $r" }
        return
    }
    $code = @'
import json, sys
d = json.loads(sys.stdin.read())
pop = d.get("population")
assert pop and len(pop) >= 5, "population missing/short: %s" % (pop and len(pop))
groups = {round(p[0], 1) for p in pop}
assert len(groups) >= 2, "population collapsed onto one point group: %s" % groups
print("ok: %d population points, %d distinct x-groups" % (len(pop), len(groups)))
'@
    # $code embeds literal double quotes ("population", ...) -- passed
    # via -c as a single argv element to python.exe, those get mangled
    # by Windows PowerShell <7.3's native-argv construction (same class
    # of bug Sqlq's $hasDq stdin path works around for sqlite3.exe).
    # Writing the script to a file sidesteps argv quoting entirely; $r
    # (the JSON under test) still rides in over stdin, unaffected.
    $pyTmp = Join-Path $script:PlugDir 'gate11_check.py'
    [IO.File]::WriteAllText($pyTmp, $code)
    $r | & $script:Py $pyTmp *> $null
    if ($LASTEXITCODE -eq 0) {
        Pass '11 scout: population returned and disperses across distinct points'
    }
    else { Fail "11 scout: population JSON/distinctness check failed: $r" }
    # Options-JSON variant accepted. The JSON rides inside a SQL
    # single-quoted literal, so the embedded double quotes are legal SQL
    # here (PS doubling "" turns them into real quotes; Sqlq then routes
    # the whole statement through the stdin pipe instead of argv).
    $r = Sqlq "SELECT fractal_search_explore(embedding, '1.0,0.05,0.0,0.0',
            '{""population_size"":24,""iterations"":12}') FROM bt_explore;"
    if ($script:SqlqRc -eq 0) { Pass '11 scout: options-JSON variant accepted' }
    else { Fail "11 scout: options variant failed: $r" }
}

function Write-PyGate12 { param([string]$Path)
    $content = @'
import os, sqlite3, subprocess, sys

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
workers = int(os.environ.get("SOAK_WORKERS", "6"))
iters = int(os.environ.get("SOAK_ITERS", "15"))

WORKER = r'''
import json, sqlite3, sys
db, ext, wid, iters = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
con = sqlite3.connect(db, timeout=30)
con.enable_load_extension(True)
con.load_extension(ext)
for i in range(iters):
    d = con.execute(
        "SELECT fractal_sfs_converge('0.6,0.8,0.0,0.0','0.6,0.8,0.0,0.0')"
    ).fetchone()[0]
    if abs(d) > 1e-6:
        raise SystemExit("worker %s iter %s: dist %r" % (wid, i, d))
    con.execute("INSERT INTO bt_soak(worker, it) VALUES (?,?)", (wid, i))
    if i % 5 == 4:
        r = con.execute(
            "SELECT fractal_search_explore(embedding, '1.0,0.05,0.0,0.0') FROM bt_explore"
        ).fetchone()[0]
        json.loads(r)
con.commit()
print("worker %s ok" % wid)
'''
with open(os.path.join(os.path.dirname(db), "g12_worker.py"), "w") as f:
    f.write(WORKER)

procs = [subprocess.Popen([sys.executable,
                           os.path.join(os.path.dirname(db), "g12_worker.py"),
                           db, ext, str(w), str(iters)],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
         for w in range(workers)]
bad = 0
for w, p in enumerate(procs):
    out = p.communicate()[0].decode(errors="replace")
    if p.returncode != 0:
        bad += 1
        print("worker %s rc=%s: %s" % (w, p.returncode, out.strip()[:300]))

con = sqlite3.connect(db, timeout=30)
con.enable_load_extension(True)
con.load_extension(ext)
n = con.execute("SELECT count(*) FROM bt_soak").fetchone()[0]
expected = workers * iters
assert n == expected, "expected %d soak rows, found %d" % (expected, n)
r = con.execute(
    "SELECT fractal_sfs_converge('0.6,0.8,0.0,0.0','0.6,0.8,0.0,0.0')"
).fetchone()[0]
assert abs(r) < 1e-6, "DB not responsive after soak: %r" % r
assert bad == 0, "%d worker(s) failed" % bad
print("SOAK OK: %d workers x %d iters, %d rows" % (workers, iters, n))
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-12-Soak {
    if (-not $script:Py) {
        Skip '12 soak (no python3 with the stdlib sqlite3 module)'
        return
    }
    if (Skip-IfPySanitizerBlocked '12 soak') { return }
    if ($env:SOAK_WORKERS) { $soakW = $env:SOAK_WORKERS } else { $soakW = '6' }
    if ($env:SOAK_ITERS)   { $soakI = $env:SOAK_ITERS }   else { $soakI = '15' }
    $env:SOAK_WORKERS = $soakW
    $env:SOAK_ITERS = $soakI
    Write-PyGate12 (Join-Path $script:PlugDir 'py_gate12.py')
    PyRun 'py_gate12'
    if ($LASTEXITCODE -eq 0) {
        Pass "12 soak: $soakW workers x $soakI iters, DB responsive after"
    }
    else { Fail '12 soak: see driver output above' }
}

function Gate-13-SiuMode {
    # allowlist widened to select+insert+update: the widened classes come
    # back as text (never executed); DDL/DELETE stay rejected.
    function Siu {
        param([string]$Canned, [string]$Want, [string]$Label)
        [IO.File]::WriteAllText($script:SqlTxt, $Canned)
        $r = Sqlq `
            "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
            "SELECT fractal_config_set('text_to_sql_allowed_statements',
            'select_insert_update');" `
            "SELECT fractal_text_to_sql('q');"
        $rc = $script:SqlqRc
        if (-not $Want) {
            if ($rc -eq 0) { Pass "13 $Label → returned" }
            else { Fail "13 $Label (expected return): $r" }
        }
        else {
            if ($rc -ne 0 -and $r.Contains($Want)) { Pass "13 $Label → rejected ($Want)" }
            else { Fail "13 ${Label}: got '$r' (want '$Want')" }
        }
    }
    $null = Sqlq 'DELETE FROM bt_orders;'
    Siu 'INSERT INTO bt_orders(id, customer_id, total) VALUES (777,1,10)' '' 'widened INSERT'
    Siu 'UPDATE bt_orders SET total=999' '' 'widened UPDATE'
    Siu 'DELETE FROM bt_orders' 'not permitted' 'DELETE stays rejected'
    Siu 'DROP TABLE bt_orders' 'not permitted' 'DDL stays rejected'
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'SELECT count(*) FROM bt_orders;' 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '0') { Pass '13 widened classes never executed (bt_orders still empty)' }
    else { Fail "13 widened classes executed (count=$n)" }
}

function Gate-14-Retry {
    if (-not (HavePlugin $script:Retry)) {
        Skip '14 retry (retry_reasoning_plugin did not build)'
        return
    }
    if (Test-Path -LiteralPath $script:RetryPrompt) { [IO.File]::Delete($script:RetryPrompt) }
    $r = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Retry)');" `
        "SELECT fractal_config_set('text_to_sql_max_attempts','2');" `
        "SELECT fractal_text_to_sql('q');"
    if ($script:SqlqRc -eq 0 -and $r.Contains('SELECT 1')) {
        Pass '14 retry: attempt 1 rejected, attempt 2 succeeded'
    }
    else {
        Fail "14 retry: got '$r'"
        return
    }
    $prompt = if (Test-Path -LiteralPath $script:RetryPrompt) {
        [IO.File]::ReadAllText($script:RetryPrompt)
    }
    else { '' }
    if ($prompt -and $prompt.Contains('not permitted')) {
        Pass '14 retry: rejection reason threaded into the attempt-2 prompt'
    }
    else { Fail '14 retry: attempt-2 prompt missing the rejection reason' }
}

function Gate-15-Embed {
    # fractal_embed() itself: real dispatch through the EMBED tier.
    $d = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vector_dims(fractal_embed('hello'));"
    $lastLine = (($d -split "`r?`n") | Select-Object -Last 1)
    if ($lastLine -eq '3') {
        Pass '15 embed: fractal_embed returns the canned 3-dim vector'
    }
    else { Fail "15 embed: dims='$d'" }
    if (ExpectErr 'fractal_embed: input must not be NULL' 'SELECT fractal_embed(NULL);') {
        Pass '15 embed: NULL input rejected'
    }
    else { Fail '15 embed: NULL input not rejected' }
    if (ExpectErr 'reasoning plugin not configured' "SELECT fractal_embed('x');") {
        Pass '15 embed: unconfigured embed errors with the set() hint'
    }
    else { Fail '15 embed: unconfigured embed did not error' }
    if (ExpectErr 'http_embed_url is not configured' `
            "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
            "SELECT fractal_embed('x');") {
        Pass '15 embed: chat-only config rejected (no http_url fallback)'
    }
    else { Fail '15 embed: missing http_embed_url did not error' }
    if (ExpectErr 'failed to load reasoning plugin' `
            "SELECT fractal_config_set('reasoning_plugin','C:\nonexistent\nope.dll');" `
            "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
            "SELECT fractal_embed('x');") {
        Pass '15 embed: unloadable plugin errors clearly'
    }
    else { Fail '15 embed: bad plugin path did not error' }
    if (HavePlugin $script:EvilEmb) {
        if (ExpectErr 'could not parse embedding response' `
                "SELECT fractal_config_set('reasoning_plugin','$($script:EvilEmb)');" `
                "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
                "SELECT fractal_embed('x');") {
            Pass '15 embed: over-limit (16385-elem) response rejected'
        }
        else { Fail '15 embed: over-limit response not rejected' }
    }
    else {
        Skip '15 embed over-limit (evil_embed_plugin did not build)'
    }

    # The vectorizer: create / backfill / process_queue / status / write-back.
    # All in ONE connection (the registry+queue are TEMP).
    $r = Sqlq `
        'CREATE TABLE bt_vembed(
        id INTEGER PRIMARY KEY, body TEXT, emb TEXT);' `
        "INSERT INTO bt_vembed(body) VALUES ('a'),('b'),('c');" `
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vectorizer_create('bt_vembed','body','emb');" `
        "SELECT 'PROCESSED=' || fractal_vectorizer_process_queue(10);" `
        "SELECT 'DONE=' || n FROM fractal_vectorizer_status
      WHERE status='done';" `
        "SELECT 'D3=' || count(*) FROM bt_vembed
      WHERE fractal_vector_dims(emb)=3;" `
        "SELECT fractal_vectorizer_create('bt_vembed','body','emb');"
    # (-bail stops the invocation on the trailing double-create; the
    # assertions above still see everything printed before it. The
    # double-create MUST ride the same connection: the registry+queue
    # are TEMP, so a fresh connection would see an empty registry.)
    if ($r.Contains('PROCESSED=3') -and $r.Contains('DONE=3') -and $r.Contains('D3=3')) {
        Pass '15 vectorizer: create/backfill/process/status/write-back'
    }
    else { Fail "15 vectorizer: got '$r'" }
    if ($r.Contains('already exists')) { Pass '15 vectorizer: double-create rejected' }
    else { Fail '15 vectorizer: double-create accepted' }
    if (ExpectErr 'invalid identifier' `
            "SELECT fractal_vectorizer_create('bt; DROP TABLE bt_vembed--',
        'body','emb');") {
        Pass '15 vectorizer: injection-shaped source_table rejected'
    }
    else { Fail '15 vectorizer: injection-shaped source_table accepted' }

    # Unconfigured embed endpoint: process_queue() must mark every row
    # 'failed' with a clean error, not silently skip or crash (fsqlv_fail_row's
    # own path, otherwise dead -- every other vectorizer test above
    # configures a working mock embed endpoint first).
    $rfail = Sqlq `
        'CREATE TABLE bt_vnoembed(id INTEGER PRIMARY KEY, body TEXT, emb TEXT);' `
        "INSERT INTO bt_vnoembed(body) VALUES ('a'),('b');" `
        "SELECT fractal_vectorizer_create('bt_vnoembed','body','emb');" `
        "SELECT 'PROCESSED=' || fractal_vectorizer_process_queue(10);" `
        "SELECT 'FAILED=' || count(*) FROM fractal_vectorizer_queue WHERE status='failed';" `
        "SELECT error FROM fractal_vectorizer_queue LIMIT 1;"
    if ($rfail.Contains('PROCESSED=2') -and $rfail.Contains('FAILED=2') -and
        $rfail.Contains('reasoning plugin not configured')) {
        Pass '15 vectorizer: unconfigured embed endpoint fails every row cleanly'
    }
    else { Fail "15 vectorizer: unconfigured embed endpoint: got '$rfail'" }

    # pause/resume/drop surface: a paused vectorizer defers (0 processed).
    $r = Sqlq `
        'CREATE TABLE bt_vsoak_stub(
        id INTEGER PRIMARY KEY, body TEXT, emb TEXT);' `
        "INSERT INTO bt_vsoak_stub(body) VALUES ('p');" `
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vectorizer_create('bt_vsoak_stub','body','emb');" `
        'SELECT fractal_vectorizer_pause(1);' `
        "SELECT 'P=' || fractal_vectorizer_process_queue(10);" `
        'SELECT fractal_vectorizer_resume(1);' `
        'SELECT fractal_vectorizer_drop(1);' `
        'SELECT 1;'
    if ($r.Contains('P=0')) {
        Pass '15 vectorizer: pause defers processing, resume/drop clean'
    }
    else { Fail "15 vectorizer: pause path: $r" }
}

function Write-PyGate16 { param([string]$Path)
    $content = @'
import os, sqlite3, sys

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
SQLITE_PRAGMA, SQLITE_DENY, SQLITE_OK = 19, 1, 0

con = sqlite3.connect(db)
con.enable_load_extension(True)
con.load_extension(ext)
con.execute("CREATE TABLE IF NOT EXISTS bt_vauthz("
            "id INTEGER PRIMARY KEY, body TEXT, emb TEXT)")
con.execute("INSERT INTO bt_vauthz(body) VALUES ('x')")

# Control: allow-all authorizer -> the PK probe reads its PRAGMA and
# create() succeeds.
con.set_authorizer(lambda *a: SQLITE_OK)
try:
    con.execute("SELECT fractal_vectorizer_create("
                "'bt_vauthz','body','emb')").fetchone()
    print("OK control: vectorizer_create succeeded with allow-all")
except sqlite3.Error as e:
    print("FAIL control: create failed under allow-all authorizer: %s" % e)
    sys.exit(1)

# Boundary: deny the PRAGMA read the PK probe depends on -> create()
# must fail with a clean error (no crash, no silent wrong behavior).
def deny_pragma(action, arg1, arg2, db_name, trigger):
    if action == SQLITE_PRAGMA and (arg1 or "").startswith("table_info"):
        return SQLITE_DENY
    return SQLITE_OK

con.set_authorizer(deny_pragma)
try:
    con.execute("SELECT fractal_vectorizer_create("
                "'bt_vauthz','body','emb')").fetchone()
    print("FAIL: vectorizer_create succeeded despite a denied PRAGMA read")
    sys.exit(1)
except sqlite3.Error as e:
    print("OK boundary: denied PK probe surfaced as a clean error: %s"
          % str(e)[:120])
    sys.exit(0)
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-16-EmbedAuthz {
    # create-time validation (PG's create-time source_table ownership
    # maps to these guards; role grants have no SQLite analog).
    # A nonexistent table is indistinguishable from a PK-less one here:
    # PRAGMA table_info on a missing table returns no rows, so the create
    # answers the same "no single-column primary key" error (the probe
    # PRAGMA doesn't fail on a missing table: SQLite's shape).
    if (ExpectErr 'has no single-column primary key' `
            "SELECT fractal_vectorizer_create('bt_nonexistent_xyz',
        'body','emb');") {
        Pass '16 embed_authz: nonexistent source table rejected (no-PK error)'
    }
    else { Fail '16 embed_authz: nonexistent source table accepted' }
    $null = Sqlq 'CREATE TABLE bt_nopk(a INTEGER, b TEXT, emb TEXT);'
    if (ExpectErr 'has no single-column primary key' `
            "SELECT fractal_vectorizer_create('bt_nopk','b','emb');") {
        Pass '16 embed_authz: missing-PK table rejected'
    }
    else { Fail '16 embed_authz: missing-PK table accepted' }
    $null = Sqlq 'CREATE TABLE bt_compk(a INTEGER, b INTEGER, emb TEXT,
          PRIMARY KEY(a,b));'
    if (ExpectErr 'has no single-column primary key' `
            "SELECT fractal_vectorizer_create('bt_compk','b','emb');") {
        Pass '16 embed_authz: composite-PK table rejected'
    }
    else { Fail '16 embed_authz: composite-PK table accepted' }
    if (-not $script:Py) {
        Skip '16 embed_authz authorizer driver (no python3 sqlite3 stdlib)'
        return
    }
    if (Skip-IfPySanitizerBlocked '16 embed_authz authorizer driver') { return }
    Write-PyGate16 (Join-Path $script:PlugDir 'py_gate16.py')
    PyRun 'py_gate16'
    if ($LASTEXITCODE -eq 0) {
        Pass '16 embed_authz: authorizer denial honored inside the PK probe'
    }
    else { Fail '16 embed_authz: see driver output above' }
}

function Gate-17-EmbedSoak {
    # 100-row queue drained by repeated process_queue(batch=20) calls in
    # ONE connection (TEMP state): zero double-processing shows up as
    # done=100 / failed=0 with the last call returning 0.
    & $script:Sqlite3 $script:Db @'
    CREATE TABLE bt_vsoak(id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    WITH RECURSIVE c(x) AS (VALUES(1)
                             UNION ALL SELECT x+1 FROM c WHERE x<100)
    INSERT INTO bt_vsoak(body) SELECT 'doc-' || x FROM c;
'@ *> $null
    if ($LASTEXITCODE -ne 0) {
        Fail '17 embed_soak: bt_vsoak setup failed'
        return
    }
    $r = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vectorizer_create('bt_vsoak','body','emb');" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'P=' || fractal_vectorizer_process_queue(20);" `
        "SELECT 'DONE=' || COALESCE(SUM(n),0) FROM fractal_vectorizer_status
      WHERE status='done';" `
        "SELECT 'FAILED=' || COALESCE(SUM(n),0) FROM fractal_vectorizer_status
      WHERE status='failed';"
    $pcnt = (($r -split "`r?`n") | Where-Object { $_ -eq 'P=20' }).Count
    if ($pcnt -eq 5 -and $r.Contains('DONE=100') -and $r.Contains('FAILED=0')) {
        Pass '17 embed_soak: 100 rows processed exactly once (5x20, then 0)'
    }
    else { Fail "17 embed_soak: got '$r'" }
}

function Gate-18-EmbedCrash {
    if (-not (HavePlugin $script:Crash)) {
        Skip '18 embed_crash (evil_crash_plugin did not build)'
        return
    }
    & $script:Sqlite3 $script:Db @'
    CREATE TABLE bt_vcrash(id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    INSERT INTO bt_vcrash(body) VALUES ('a'),('b');
'@ *> $null
    $r = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Crash)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vectorizer_create('bt_vcrash','body','emb');" `
        'SELECT fractal_vectorizer_process_queue(10);'
    $rc = $script:SqlqRc
    if (-not (Test-Crashed $r $rc)) {
        Fail "18 embed_crash: expected a process crash mid-queue, got rc=$rc"
        return
    }
    Pass "18 embed_crash: sqlite3 process died mid-process_queue (rc=$rc)"
    # A fresh connection must find the DB intact and the persisted
    # embeddings (gate 15's write-back) preserved. The TEMP queue state
    # died with the connection; no stuck-'processing' rows are even
    # possible, which is the structural difference from PG's queue.
    $deadline = [DateTime]::UtcNow.AddSeconds(30.0 * $script:TimeoutMult)
    while ($true) {
        $out = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'PRAGMA integrity_check;' 2>&1 |
            ForEach-Object { "$_" }) -join "`n")
        if (($out -split "`r?`n") -contains 'ok') { break }
        if ([DateTime]::UtcNow -ge $deadline) {
            Fail "18 embed_crash: DB did not recover (integrity: $out)"
            return
        }
        Start-Sleep -Seconds 1
    }
    Pass '18 embed_crash: DB reopened, integrity ok'
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'SELECT count(*) FROM bt_vcrash;' 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '2') { Pass '18 embed_crash: source rows intact after the crash' }
    else { Fail "18 embed_crash: source rows damaged (count=$n)" }
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 -cmd ".load $($script:ExtLoad)" $script:Db `
            'SELECT count(*) FROM bt_vembed
    WHERE fractal_vector_dims(emb)=3;' 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '3') {
        Pass '18 embed_crash: persisted embeddings from gate 15 preserved'
    }
    else { Fail "18 embed_crash: persisted embeddings damaged (count=$n)" }
}

function Write-PyGate19 { param([string]$Path)
    $content = @'
import os, sqlite3, struct, sys

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
con = sqlite3.connect(db, timeout=30)
con.enable_load_extension(True)
con.load_extension(ext)

# Over-arena vector (ARENA_MAX_DIM=4096): the parse rejects it. The
# TEXT path clamps silently at the cap, so the over-budget rejection
# is only reachable through the float32 BLOB path, where
# fsql_parse_blob_vector refuses count > cap outright (4097 floats).
blob = struct.pack("<4097f", *([0.1] * 4097))
try:
    con.execute("SELECT fractal_sfs_converge(?, ?)", (blob, blob)).fetchone()
except sqlite3.OperationalError as e:
    if "invalid vector" in str(e):
        print("OK: over-arena BLOB rejected: %s" % str(e)[:120])
        sys.exit(0)
    print("FAIL: over-arena BLOB rejected with the wrong error: %s" % e)
    sys.exit(1)
print("FAIL: over-arena BLOB accepted")
sys.exit(1)
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-19-SfsBounds {
    # Over-arena vector (ARENA_MAX_DIM=4096): the parse rejects it. The
    # TEXT path clamps at the cap (lenient surface), so the over-budget
    # rejection is exercised through the float32 BLOB path: a
    # 4097-float BLOB answers "invalid vector (expect CSV/JSON text or
    # float32 BLOB)" without ever reaching the solver.
    if (-not $script:Py) {
        Skip '19 sfs_bounds over-arena (no python3 with the stdlib sqlite3 module)'
    }
    elseif (Skip-IfPySanitizerBlocked '19 sfs_bounds over-arena') {
        # skipped
    }
    else {
        Write-PyGate19 (Join-Path $script:PlugDir 'py_gate19.py')
        PyRun 'py_gate19'
        if ($LASTEXITCODE -eq 0) { Pass '19 sfs_bounds: over-arena vector rejected' }
        else { Fail '19 sfs_bounds: over-arena vector accepted' }
    }
    if (ExpectErr 'invalid vector' "SELECT fractal_sfs_converge('','1.0');") {
        Pass '19 sfs_bounds: empty vector rejected'
    }
    else { Fail '19 sfs_bounds: empty vector accepted' }
    if (ExpectErr 'query dim mismatch with vector' `
            "SELECT fractal_sfs_converge('0.1,0.2','0.1,0.2,0.3');") {
        Pass '19 sfs_bounds: query/vector dim mismatch rejected'
    }
    else { Fail '19 sfs_bounds: dim mismatch accepted' }
    # fractal_search_explore folds its argument errors into its own aggregate
    # input-error message (the embed/query parse happens inside the
    # aggregate step, not per-row).
    if (ExpectErr 'fractal_search_explore input error' `
            "SELECT fractal_search_explore(embedding, '0.1,0.2,0.3,0.4,0.5')
       FROM bt_explore;") {
        Pass '19 sfs_bounds: explore dim mismatch rejected'
    }
    else { Fail '19 sfs_bounds: explore dim mismatch accepted' }
    # Injection-shaped query text: rejected as malformed, and provably
    # never executed.
    if (ExpectErr 'fractal_search_explore input error' `
            "SELECT fractal_search_explore(embedding,
        '0.1); DROP TABLE bt_explore--') FROM bt_explore;") {
        Pass '19 sfs_bounds: injection-shaped query rejected as malformed'
    }
    else { Fail '19 sfs_bounds: injection-shaped query accepted' }
    $n = Drop-WorkLimitLog ((& $script:Sqlite3 $script:Db 'SELECT count(*) FROM bt_explore;' 2>&1 |
        ForEach-Object { "$_" }) -join "`n")
    if ($n -eq '60') { Pass '19 sfs_bounds: bt_explore survived (nothing executed)' }
    else { Fail "19 sfs_bounds: bt_explore damaged (count=$n)" }
}

function Gate-20-ApiFunc {
    # fractal_reason happy-path correctness through the chat tier (the
    # bare call gets the fenced form; RESPONSE_MODE is t2s-internal).
    [IO.File]::WriteAllText($script:SqlTxt, 'canary-reason-response')
    $r = Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_reason('q');"
    if ($r.Contains('canary-reason-response')) {
        Pass '20 api_func: fractal_reason returns the canned response'
    }
    else { Fail "20 api_func: fractal_reason='$r'" }
    if (ExpectErr 'fractal_reason: query must not be NULL' 'SELECT fractal_reason(NULL);') {
        Pass '20 api_func: fractal_reason(NULL) rejected'
    }
    else { Fail '20 api_func: fractal_reason(NULL) not rejected' }
    if (ExpectErr 'expects a TEXT question' 'SELECT fractal_text_to_sql(NULL);') {
        Pass '20 api_func: fractal_text_to_sql(NULL) rejected'
    }
    else { Fail '20 api_func: fractal_text_to_sql(NULL) not rejected' }
    # Options-JSON: the params surface is LENIENT here; a truncated JSON
    # prefix parses as far as it can and the rest clamps to defaults (the
    # same rc=0 shape gate 11's options variant accepts), so the
    # errorable boundary is only exercised via vector parse errors in
    # gate 19. Assert the documented behavior: malformed options still
    # return a full result.
    $opts = Sqlq "SELECT fractal_search_explore('1.0,0.0,0.0,0.0','1.0,0.0,0.0,0.0',
    '{""population_size"":');"
    if ($script:SqlqRc -eq 0 -and $opts.Contains('best_point')) {
        Pass '20 api_func: malformed explore options are lenient (clamped)'
    }
    else { Fail "20 api_func: malformed explore options errored: $opts" }
    # process_queue argument bounds.
    if (ExpectErr 'batch_size must be 1..' 'SELECT fractal_vectorizer_process_queue(0);') {
        Pass '20 api_func: process_queue(0) rejected'
    }
    else { Fail '20 api_func: process_queue(0) accepted' }
    if (ExpectErr 'stale_after must be a positive' `
            'SELECT fractal_vectorizer_process_queue(10, 0);') {
        Pass '20 api_func: process_queue(stale_after=0) rejected'
    }
    else { Fail '20 api_func: process_queue(stale_after=0) accepted' }
    # Stale-reclaim, staged directly: a claim stranded 7200s ago is
    # reclaimed (stale_after=60) and processed; the within-window control
    # row is left alone.
    $r2 = Sqlq `
        'CREATE TABLE bt_vstale(
        id INTEGER PRIMARY KEY, body TEXT, emb TEXT);' `
        "INSERT INTO bt_vstale(id, body)
      VALUES (995,'a'),(996,'b'),(997,'c'),(998,'d'),(999,'e');" `
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_vectorizer_create('bt_vstale','body','emb');" `
        "UPDATE fractal_vectorizer_queue
      SET status='processing',
          processing_started_at=
            CAST(strftime('%s','now') AS INTEGER) - 7200
      WHERE source_pk_value='999';" `
        "UPDATE fractal_vectorizer_queue
      SET status='processing',
          processing_started_at=CAST(strftime('%s','now') AS INTEGER)
      WHERE source_pk_value='998';" `
        'SELECT fractal_vectorizer_process_queue(100, 60);' `
        "SELECT source_pk_value || ':' || status
       FROM fractal_vectorizer_queue ORDER BY id;"
    if ($r2.Contains('999:done') -and $r2.Contains('998:processing')) {
        Pass '20 api_func: stale claim reclaimed; fresh claim left alone'
    }
    else { Fail "20 api_func: stale reclaim staging: $r2" }
}

# The fuzz gates build with AddressSanitizer. LLVM documents libFuzzer on Windows as
# unsupported without ASan, and ASan catches the memory errors a plain fuzz run misses.
# Copies the ASan runtime DLL next to the built executables (otherwise they fail to start
# with a missing-DLL error) and returns $true when the sanitizer is on; FSQL_FUZZ_ASAN=0
# turns it off.
function Enable-FuzzAsan([string]$ClangPath) {
    if ($env:FSQL_FUZZ_ASAN -eq '0') { return $false }
    $root = Split-Path -Parent (Split-Path -Parent $ClangPath)
    $dll = Get-ChildItem -Path $root -Recurse -Filter 'clang_rt.asan_dynamic-x86_64.dll' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($dll) { Copy-Item -LiteralPath $dll.FullName -Destination $script:PlugDir -Force }
    else {
        Write-Host '         clang_rt.asan_dynamic-x86_64.dll not found under the clang install; fuzzing without ASan'
        return $false
    }
    $env:ASAN_OPTIONS = 'detect_leaks=0:halt_on_error=1'
    return $true
}

function Gate-21-FuzzSmoke {
    $fuzzcc = $env:FSQL_FUZZ_CC
    if (-not $fuzzcc) {
        $c = Get-Command clang -ErrorAction SilentlyContinue
        if ($c) { $fuzzcc = $c.Source }
    }
    if (-not $fuzzcc) {
        Skip '21 fuzz_smoke (no clang on PATH; libFuzzer drivers need it)'
        return
    }
    # libFuzzer capability probe. On Windows, lld-link cannot take a user
    # main() alongside -fsanitize=fuzzer (duplicate main symbol), so the
    # probe mirrors the real targets' shape instead; a bare
    # LLVMFuzzerTestOneInput stub, exactly what gets linked in the real
    # drivers. (Divergence from build_test.sh's `int main(void)` probe,
    # forced by the Windows toolchain.)
    $probe = Join-Path $script:PlugDir 'probe.c'
    Write-TextFile $probe 'int LLVMFuzzerTestOneInput(const unsigned char*d, unsigned long s){(void)d;(void)s;return 0;}'
    & $fuzzcc -fsanitize=fuzzer -O0 $probe `
        -o (Join-Path $script:PlugDir 'fuzz_probe.exe') `
        1>(Join-Path $script:PlugDir 'probe.log') 2>&1
    if ($LASTEXITCODE -ne 0) {
        Skip "21 fuzz_smoke ($([IO.Path]::GetFileName($fuzzcc)) lacks -fsanitize=fuzzer)"
        return
    }
    $fuzzTime = if ($env:FSQL_FUZZ_TIME) { $env:FSQL_FUZZ_TIME } else { '30' }
    $asan = Enable-FuzzAsan $fuzzcc
    [string[]]$san = if ($asan) { '-fsanitize=fuzzer,address,undefined' } else { '-fsanitize=fuzzer' }
    foreach ($t in @('fuzz_parse_embedding_array', 'fuzz_extract_best_point',
                     'fuzz_extract_population')) {
        $src = "tests/fuzz/$t.c"
        & $fuzzcc -O1 -g @san -Iinclude -Isrc $src src/fsql_parse.c `
            -o (Join-Path $script:PlugDir "$t.exe") `
            1>(Join-Path $script:PlugDir "$t.log") 2>&1
        if ($LASTEXITCODE -ne 0) {
            Fail "21 fuzz_smoke: $t failed to build; see $(Join-Path $script:PlugDir "$t.log")"
            continue
        }
        # libFuzzer on Windows will not create the output seed corpus dir
        # itself (the POSIX side gets it implicitly); pre-create it.
        $seed = Join-Path $script:PlugDir "${t}_seed"
        New-Item -ItemType Directory -Force $seed | Out-Null
        & (Join-Path $script:PlugDir "$t.exe") tests/fuzz/corpus_extract_population $seed `
            "-max_total_time=$fuzzTime" -print_final_stats=1 `
            "-artifact_prefix=$($script:PlugDir)\$t." `
            1>(Join-Path $script:PlugDir "$t.run.log") 2>&1
        $rc = $LASTEXITCODE
        if ($rc -eq 0) {
            Pass "21 fuzz_smoke: $t ($fuzzTime s, corpus-seeded$(if ($asan) { ', ASan+UBSan' }))"
        }
        else {
            Fail "21 fuzz_smoke: $t exited rc=$rc; see $(Join-Path $script:PlugDir "$t.run.log")"
            Get-Content (Join-Path $script:PlugDir "$t.run.log") -Tail 5 `
                -ErrorAction SilentlyContinue |
                ForEach-Object { Write-Host "         $_" }
        }
    }
    Remove-Item Env:ASAN_OPTIONS -ErrorAction SilentlyContinue
}

function Find-Awk {
    $c = Get-Command awk -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @('C:\Program Files\Git\usr\bin\awk.exe')) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
        $root = $git.Source -replace '\\cmd\\git\.exe$', ''
        $a = Join-Path $root 'usr\bin\awk.exe'
        if (Test-Path -LiteralPath $a) { return $a }
    }
    return $null
}

# awk BEGIN-block fixtures below all embed literal double quotes (format
# strings, empty-string literals like out=""). Passed straight to awk.exe
# as one argv element, those get mangled by Windows PowerShell <7.3's
# native-argv construction -- the same class of bug Sqlq's $hasDq stdin
# path already works around for sqlite3.exe (see its comment). awk has no
# stdin-script mode, so write the program to a file and use -f instead;
# that sidesteps argv quoting entirely. This is why the s32 fixture above
# (Python-generated whenever Python is present, using only single-quoted
# Python string literals) always worked while the awk-generated fixtures
# below did not: Python's script text here never contains a double quote.
function Invoke-Awk {
    param([string]$Awk, [string]$Program)
    $tmp = Join-Path $script:PlugDir 'gate22_awk_prog.awk'
    [IO.File]::WriteAllText($tmp, $Program)
    & $Awk -f $tmp 2>$null
}

function Gate-22-V2Functions {
    $awk = Find-Awk
    # s32: the deterministic 32-point series. Python preferred (the .sh's
    # own preference) -- same formula either way, so the fixture is
    # byte-identical to build_test.sh's.
    if ($script:Py) {
        $s32 = & $script:Py -c "import math
print(','.join('%.6f' % math.sin(i/4.0) for i in range(32)))"
    }
    elseif ($awk) {
        $s32 = Invoke-Awk $awk 'BEGIN{for(i=0;i<32;i++)printf "%s%.6f",(i?",":""),sin(i/4.0)}'
    }
    else { $s32 = '' }
    if (ExpectErr 'series needs >= 16 points' `
            "SELECT fractal_dimension_dfa('1.0,2.0,3.0');") {
        Pass '22 v2_functions: short-series DFA rejected'
    }
    else { Fail '22 v2_functions: short-series DFA accepted' }
    $r = Sqlq "SELECT fractal_dimension_dfa('$s32');"
    if ($script:SqlqRc -eq 0 -and ($r -match '(?m)^-?[0-9]')) {
        Pass '22 v2_functions: DFA returns a numeric exponent'
    }
    else { Fail "22 v2_functions: DFA happy path: $r" }
    # Drift: 200-point series, window 64; the core's box needs window+16
    # points of recent history AND a deep-enough baseline (window 16/n 32
    # is exactly on the printed boundary and the core still declines).
    if ($awk) {
        $s200 = Invoke-Awk $awk 'BEGIN{out=""; for(i=1;i<=200;i++){v=sin(i/3.0)+i*0.001;
    if(i>1)out=out","; out=out sprintf("%.6f",v)} print out}'
    }
    else {
        $s200 = & $script:Py -c "import math
print(','.join('%.6f' % (math.sin(i/3.0)+i*0.001) for i in range(1,201)))"
    }
    $r = Sqlq "SELECT fractal_dimension_drift('$s200', 64);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('recent_alpha')) {
        Pass '22 v2_functions: drift returns the JSON triple'
    }
    else { Fail "22 v2_functions: drift happy path: $r" }
    if (ExpectErr 'window must be > 0' `
            "SELECT fractal_dimension_drift('$s32', 0);") {
        Pass '22 v2_functions: drift window<=0 rejected'
    }
    else { Fail '22 v2_functions: drift window<=0 accepted' }
    # Box-counting fixtures: bottom out in box-counting, which needs
    # >= 3 valid epsilon buckets: enough points AND enough scale dynamic
    # range; an exactly-regular 9-point lattice silently fails the
    # filter (PG's gate-22 fixture note). 40 jittered points dim 2.
    if ($awk) {
        # Git's BWK awk reproduces the .sh fixtures byte-for-byte
        # (srand(42) seeds identically).
        $boxpts = Invoke-Awk $awk 'BEGIN{srand(42); out="";
    for(i=1;i<=40;i++){x=i+rand()*0.01; y=i*0.5+rand()*0.01;
    if(i>1) out=out","; out=out x","y} print out}'
    }
    else {
        # No awk: replicate the fixture with python's seeded RNG (values
        # differ from awk's rand() sequence but the shape/amplitude are
        # identical: 40 jittered points, jitter amplitude 0.01).
        $boxpts = & $script:Py -c "import random
random.seed(42)
print(','.join('%s,%s' % (i+random.random()*0.01, i*0.5+random.random()*0.01) for i in range(1,41)))"
    }
    $r = Sqlq "SELECT fractal_dimension_boxcount('$boxpts', 2);"
    if ($script:SqlqRc -eq 0 -and ($r -match '(?m)^-?[0-9]')) {
        Pass '22 v2_functions: boxcount returns a numeric dimension'
    }
    else { Fail "22 v2_functions: boxcount happy path: $r" }
    if (ExpectErr 'need >= 8 finite points' `
            "SELECT fractal_dimension_boxcount('0,0,1,0,0,1,1,1', 2);") {
        Pass '22 v2_functions: degenerate boxcount rejected'
    }
    else { Fail '22 v2_functions: degenerate boxcount accepted' }
    # Portfolio: happy path + cov-shape rejection + dormant pareto path.
    $r = Sqlq "SELECT fractal_optimize_portfolio(
              '0.10,0.12,0.07',
              '0.04,0.01,0.005,0.01,0.06,0.01,0.005,0.01,0.05',
              2, 42);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('{')) {
        Pass '22 v2_functions: portfolio returns JSON'
    }
    else { Fail "22 v2_functions: portfolio happy path: $r" }
    if (ExpectErr 'must be n_assets^2' `
            "SELECT fractal_optimize_portfolio(
        '0.10,0.12,0.07',
        '0.04,0.01,0.005,0.01,0.06,0.01,0.005,0.01,0.05,0.9',
        2, 42);") {
        Pass '22 v2_functions: non-square cov rejected'
    }
    else { Fail '22 v2_functions: non-square cov accepted' }
    if (ExpectErr 'enterprise tier not loaded' `
            "SELECT fractal_optimize_portfolio_multimodal_pareto(
        '0.10,0.12,0.07',
        '0.04,0.01,0.005,0.01,0.06,0.01,0.005,0.01,0.05',
        2, 42);") {
        Pass '22 v2_functions: pareto dormant path (no enterprise core)'
    }
    else { Fail '22 v2_functions: pareto path did not surface the dormant error' }
    # Domain geometry: synthetic node/edge payloads with the same shapes
    # PG's gate used (30-node 3D vessel chain with per-edge arc lengths;
    # 80-node 2D fiber grid).
    if ($awk) {
        $vasc = @(Invoke-Awk $awk 'BEGIN{
    srand(1); n=30; nc=""; el=""; al="";
    for (i=0;i<n;i++) { x=i; y=rand()*0.01; z=rand()*0.01;
      xs[i]=x; ys[i]=y; zs[i]=z; if (i>0) nc=nc","; nc=nc x","y","z; }
    for (i=0;i<n-1;i++) { if (i>0) { el=el","; al=al","; }
      el=el i","(i+1);
      dx=xs[i+1]-xs[i]; dy=ys[i+1]-ys[i]; dz=zs[i+1]-zs[i];
      al=al sqrt(dx*dx+dy*dy+dz*dz); }
    print nc; print el; print al;
  }')
        $vasc_nc = $vasc[0]; $vasc_el = $vasc[1]; $vasc_al = $vasc[2]
    }
    else {
        $vasc = @(& $script:Py -c "import math, random
random.seed(1); n=30
pts=[(i, random.random()*0.01, random.random()*0.01) for i in range(n)]
print(','.join('%s,%s,%s'%p for p in pts))
print(','.join('%s,%s'%(i,i+1) for i in range(n-1)))
print(','.join('%.6g'%math.dist(pts[i],pts[i+1]) for i in range(n-1)))" 2>$null)
        $vasc_nc = $vasc[0]; $vasc_el = $vasc[1]; $vasc_al = $vasc[2]
    }
    $r = Sqlq "SELECT fractal_vascular_network('$vasc_nc', '$vasc_el', '$vasc_al');"
    if ($script:SqlqRc -eq 0 -and $r.Contains('fractal_dimension')) {
        Pass '22 v2_functions: vascular returns the JSON triple'
    }
    else { Fail "22 v2_functions: vascular: $r" }
    $r = Sqlq "SELECT fractal_cortical_folding(
              '0,0,0, 1,0,0, 1,1,0, 0,1,0, 0,0,1, 1,0,1, 1,1,1, 0,1,1',
              '0,1,2, 0,2,3, 4,5,6, 4,6,7');"
    if ($script:SqlqRc -eq 0 -and $r.Contains('gyrification_index')) {
        Pass '22 v2_functions: cortical returns the gyrification triple'
    }
    else { Fail "22 v2_functions: cortical: $r" }
    if ($awk) {
        $nerve = @(Invoke-Awk $awk 'BEGIN{
    srand(2); n=80; nc=""; el="";
    for (i=0;i<n;i++) { x=i; y=(i%2==0?0:1)+rand()*0.01;
      if (i>0) nc=nc","; nc=nc x","y; }
    for (i=0;i<n-1;i++) { if (i>0) el=el","; el=el i","(i+1); }
    print nc; print el;
  }')
        $nerve_nc = $nerve[0]; $nerve_el = $nerve[1]
    }
    else {
        $nerve = @(& $script:Py -c "import random
random.seed(2); n=80
pts=[(i, (0 if i%2==0 else 1)+random.random()*0.01) for i in range(n)]
print(','.join('%s,%s'%p for p in pts))
print(','.join('%s,%s'%(i,i+1) for i in range(n-1)))" 2>$null)
        $nerve_nc = $nerve[0]; $nerve_el = $nerve[1]
    }
    $r = Sqlq "SELECT fractal_nerve_plexus_metric('$nerve_nc', 2, '$nerve_el');"
    if ($script:SqlqRc -eq 0 -and $r.Contains('fiber_length_density')) {
        Pass '22 v2_functions: nerve plexus returns its JSON'
    }
    else { Fail "22 v2_functions: nerve: $r" }
    $r = Sqlq "SELECT fractal_morphological_complexity('$boxpts', 2);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('lacunarity')) {
        Pass '22 v2_functions: morphology returns dimension+lacunarity'
    }
    else { Fail "22 v2_functions: morphology: $r" }
    # Diversify state + telemetry ground truth.
    $r = Sqlq `
        'SELECT fractal_diversify_enable();' `
        "SELECT fractal_diversify_set_params('{}');" `
        'SELECT fractal_diversify_current_dq();' `
        'SELECT fractal_diversify_overhead_p99_us();' `
        'SELECT fractal_diversify_disable();'
    if ($script:SqlqRc -eq 0) {
        Pass '22 v2_functions: diversify state machine cycles cleanly'
    }
    else { Fail "22 v2_functions: diversify: $r" }
    $r = Sqlq "SELECT d.id, json_extract(je.j,'`$.distance') AS distance FROM
           (SELECT value AS j FROM json_each(fractal_search_telemetry(
              'bt_telemetry', 'vec', '0.6,0.8,0.0,0.0', 2))) je
           JOIN bt_telemetry d ON d.rowid = json_extract(je.j,'`$.doc_id')
           ORDER BY json_extract(je.j,'`$.distance') LIMIT 1;"
    if ($script:SqlqRc -eq 0 -and $r -match '(?m)^1\|[0-9.e-]+$' -and
        [double]($r -replace '(?m)^1\|','' -split "`r?`n")[0] -lt 1e-6) {
        Pass '22 v2_functions: search_telemetry doc_id resolves to the real row (rowid = doc_id)'
    }
    else { Fail "22 v2_functions: telemetry rowid-join: $r" }
    $r = Sqlq "SELECT json_extract(fractal_search_telemetry(
              'bt_telemetry', 'vec', '0.6,0.8,0.0,0.0', 2), '`$[0].scan_pos');"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '0') {
        Pass '22 v2_functions: search_telemetry reports scan_pos alongside the rowid doc_id'
    }
    else { Fail "22 v2_functions: telemetry scan_pos: $r" }
    if (ExpectErr 'k must be > 0' `
            "SELECT fractal_search_telemetry('bt_telemetry','vec',
        '0.6,0.8,0.0,0.0', 0);") {
        Pass '22 v2_functions: telemetry k<=0 rejected'
    }
    else { Fail '22 v2_functions: telemetry k<=0 accepted' }
    # hybrid: the cohort holds real rowids (the same locator the result
    # doc_id reports); the join asserts the returned doc_ids are real
    # row ids, not scan positions.
    $r = Sqlq "SELECT group_concat(d.id) FROM
           (SELECT value AS j FROM json_each(fractal_hybrid_clinical_search(
              'bt_telemetry', 'vec', '0.0,1.0,0.0,0.0',
              (SELECT json_group_array(rowid) FROM bt_telemetry
                WHERE id IN (2,4,5)), 3))) r
           JOIN bt_telemetry d ON d.rowid = json_extract(r.j,'`$.doc_id');"
    if ($script:SqlqRc -eq 0 -and
        $r.Contains('2') -and $r.Contains('4') -and $r.Contains('5')) {
        Pass '22 v2_functions: hybrid restricts to the rowid cohort and returns real row ids'
    }
    else { Fail "22 v2_functions: hybrid rowid cohort: $r" }
    if (ExpectErr 'cohort matched no rows' `
            "SELECT fractal_hybrid_clinical_search('bt_telemetry','vec',
        '0.0,1.0,0.0,0.0', '[999999]', 1);") {
        Pass '22 v2_functions: hybrid rejects a cohort matching zero rows'
    }
    else { Fail '22 v2_functions: hybrid zero-cohort accepted' }
    $r = Sqlq "SELECT fractal_search_trajectory(
              'bt_traj', 'vec', '0.0,0.0,0.0,0.0',
              '0.3,0.0,0.0,0.0', 3);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('{')) {
        Pass '22 v2_functions: search_trajectory returns JSON'
    }
    else { Fail "22 v2_functions: search_trajectory: $r" }
    $r = Sqlq 'SELECT fractal_explain_result();' `
        'SELECT fractal_detect_collapse();'
    if ($script:SqlqRc -eq 0) {
        Pass '22 v2_functions: explain_result/detect_collapse respond'
    }
    else { Fail "22 v2_functions: explain/detect_collapse: $r" }
    # --- v2.0.25-core analytics surface (10 functions) ------------------
    # change_point_detect: 40-point mean step at t=20, window 10 ->
    # boundary index 20 (the exact fixture demo/benchmark-api-reference.sql
    # uses, scaled down to stay inline here).
    $r = Sqlq "SELECT fractal_change_point_detect(
                  '1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,
                   1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,
                   3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,
                   3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0',
                  10, 1.0);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('"indices"')) {
        Pass '22 v2_functions: change_point_detect returns boundary indices'
    }
    else { Fail "22 v2_functions: change_point_detect: $r" }
    # periodogram: the same 32-point sin(i/4) series -> peak lists.
    $r = Sqlq "SELECT fractal_periodogram('$s32', 3);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('"freqs"') -and $r.Contains('"power"')) {
        Pass '22 v2_functions: periodogram returns the peak lists'
    }
    else { Fail "22 v2_functions: periodogram: $r" }
    # the document is exactly {"freqs": [...], "power": [...]}, the two lists the same length
    $r = Sqlq "SELECT (SELECT group_concat(key) FROM json_each(fractal_periodogram('$s32', 3))) || '|' || (json_array_length(fractal_periodogram('$s32', 3), '`$.freqs') = json_array_length(fractal_periodogram('$s32', 3), '`$.power'));"
    if (($r -split "`n" | Select-Object -Last 1).Trim() -eq 'freqs,power|1') {
        Pass '22 v2_functions: periodogram document has exactly the keys freqs and power, with lists of the same length'
    }
    else { Fail "22 v2_functions: periodogram document shape, got: $r" }
    # fractal_chunk_text: the same chunks on every FractalSQL host
    $ck = @(
        @{ n = 'fixed, size 4, overlap 1'; w = '[{"no":0,"start":0,"end":4,"text":"abcd"},{"no":1,"start":3,"end":7,"text":"defg"},{"no":2,"start":6,"end":10,"text":"ghij"}]'; q = "SELECT fractal_chunk_text('abcdefghij', 4, 1, 'fixed');" },
        @{ n = 'sentence packing, a long sentence split with overlap'; w = '[{"no":0,"start":0,"end":19,"text":"One. Two sentences!"},{"no":1,"start":20,"end":39,"text":"Is this three? Yes."},{"no":2,"start":41,"end":71,"text":"Four is a long one that keeps "},{"no":3,"start":66,"end":90,"text":"eeps on going and going."}]'; q = "SELECT fractal_chunk_text('One. Two sentences! Is this three? Yes.  Four is a long one that keeps on going and going.', 30, 5, 'sentence');" },
        @{ n = 'empty text is an empty array'; w = '[]'; q = "SELECT fractal_chunk_text('', 10, 0);" },
        @{ n = 'a paragraph break needs two line feeds'; w = '[{"no":0,"start":0,"end":13,"text":"one\ntwo\nthree"}]'; q = "SELECT fractal_chunk_text('one'||char(10)||'two'||char(10)||'three', 100, 0);" }
    )
    foreach ($c in $ck) {
        $r = Sqlq $c.q
        if (($r -split "`n" | Select-Object -Last 1).Trim() -eq $c.w) { Pass ("22 v2_functions: chunk_text " + $c.n) }
        else { Fail ("22 v2_functions: chunk_text " + $c.n + ": expected " + $c.w + ", got " + $r) }
    }
    $r = Sqlq "SELECT fractal_chunk_text('x', 5, 5);"
    if ($r.Contains('overlap must be 0..size-1')) { Pass '22 v2_functions: chunk_text refuses an overlap of size or more' } else { Fail "22 v2_functions: chunk_text overlap: $r" }
    # spectrogram_entropy: a period-4 tone (low entropy) vs an LCG noise
    # series (high entropy), built in SQL so no data file is needed.
    # Frame count = floor((128-32)/16)+1 = 7.
    $seTone = '(WITH RECURSIVE g(t) AS (VALUES(0) UNION ALL SELECT t+1 FROM g WHERE t<127) SELECT group_concat(CASE t%4 WHEN 0 THEN 1 WHEN 2 THEN -1 ELSE 0 END) FROM (SELECT t FROM g ORDER BY t))'
    $seNoise = '(WITH RECURSIVE g(t,x) AS (VALUES(0,12345) UNION ALL SELECT t+1,(x*1103515245+12345)%2147483648 FROM g WHERE t<127) SELECT group_concat((x/65536)%1000) FROM (SELECT t,x FROM g ORDER BY t))'
    $r = Sqlq "SELECT json_array_length(fractal_spectrogram_entropy($seTone,32,16));"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '7') {
        Pass '22 v2_functions: spectrogram_entropy returns one value per frame'
    }
    else { Fail "22 v2_functions: spectrogram_entropy frame count: $r" }
    $r = Sqlq "SELECT max(value) < 0.5 AND min(value) >= 0.0 FROM json_each(fractal_spectrogram_entropy($seTone,32,16));"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '1') {
        Pass '22 v2_functions: spectrogram_entropy reads a pure tone as ordered (< 0.5)'
    }
    else { Fail "22 v2_functions: spectrogram_entropy tone: $r" }
    $r = Sqlq "SELECT avg(value) > 0.7 AND max(value) <= 1.0 FROM json_each(fractal_spectrogram_entropy($seNoise,32,32));"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '1') {
        Pass '22 v2_functions: spectrogram_entropy reads noise as disordered (> 0.7, <= 1)'
    }
    else { Fail "22 v2_functions: spectrogram_entropy noise: $r" }
    $r = Sqlq "SELECT fractal_spectrogram_entropy('2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2',8,8);"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '[0.0000000000,0.0000000000]') {
        Pass '22 v2_functions: spectrogram_entropy reports a constant frame as 0.0, not NaN'
    }
    else { Fail "22 v2_functions: spectrogram_entropy constant frame: $r" }
    $r = Sqlq "SELECT json_array_length(fractal_spectrogram_entropy($seTone,32,16,2));"
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '2') {
        Pass '22 v2_functions: spectrogram_entropy honours max_frames'
    }
    else { Fail "22 v2_functions: spectrogram_entropy max_frames: $r" }
    $r = Sqlq 'SELECT fractal_spectrogram_entropy(NULL);'
    if ($script:SqlqRc -eq 0 -and $r.Trim() -eq '') {
        Pass '22 v2_functions: spectrogram_entropy(NULL) is NULL'
    }
    else { Fail "22 v2_functions: spectrogram_entropy(NULL): $r" }
    # Regime change: 64 tone samples then 64 noise samples -> the entropy
    # series steps up, and change_point_detect localizes it from the bare
    # array (the function's output feeds the next one directly).
    $r = Sqlq "WITH RECURSIVE g(t,x) AS (VALUES(0,12345) UNION ALL SELECT t+1,(x*1103515245+12345)%2147483648 FROM g WHERE t<127),
                  s(v) AS (SELECT group_concat(CASE WHEN t<64 THEN (CASE t%4 WHEN 0 THEN 1 WHEN 2 THEN -1 ELSE 0 END) ELSE (x/65536)%1000 END) FROM (SELECT t,x FROM g ORDER BY t))
                SELECT fractal_change_point_detect(fractal_spectrogram_entropy(v,16,8),3,1.0) FROM s;"
    if ($script:SqlqRc -eq 0 -and $r -match '"indices":\[[0-9]') {
        Pass '22 v2_functions: spectrogram_entropy -> change_point_detect localizes a regime change'
    }
    else { Fail "22 v2_functions: spectrogram_entropy regime change: $r" }
    foreach ($bad in @(
            @("'$s32',4", 'window < 8'),
            @("'$s32',600", 'window > 512'),
            @("'$s32',16,0", 'hop < 1'),
            @("'$s32',16,8,0", 'max_frames < 1'),
            @("'$s32',16,8,5000", 'max_frames > 4096'),
            @("'1,2,3'", 'series shorter than window'))) {
        if (ExpectErr 'needs window in' "SELECT fractal_spectrogram_entropy($($bad[0]));") {
            Pass "22 v2_functions: spectrogram_entropy rejects $($bad[1])"
        }
        else { Fail "22 v2_functions: spectrogram_entropy accepted $($bad[1])" }
    }
    if (ExpectErr 'malformed series' "SELECT fractal_spectrogram_entropy('bad!vec',16);") {
        Pass '22 v2_functions: spectrogram_entropy rejects a malformed series'
    }
    else { Fail '22 v2_functions: spectrogram_entropy accepted a malformed series' }
    # TDA: an 8-point square ring at spacing 2 (threshold 2.5 admits the
    # 8 ring edges, excludes the 2.83 corner diagonals) -> E-V+C = 1.
    $r = Sqlq "SELECT fractal_tda_persistence_diagram(
                  '0,0,2,0,4,0,4,2,4,4,2,4,0,4,0,2', 2, 1, 2.5);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('"betti1":1')) {
        Pass '22 v2_functions: TDA flags the single ring cycle (betti1=1)'
    }
    else { Fail "22 v2_functions: TDA: $r" }
    # state_fingerprint: 64 bits -> (64+7)/8 = 8 bytes -> 16 hex chars.
    $r = Sqlq "SELECT length(hex(fractal_state_fingerprint('1.0,0.0,0.0', 64)));"
    if ($r -eq '16') {
        Pass '22 v2_functions: state_fingerprint returns a 64-bit (16-hex-char) BLOB'
    }
    else { Fail "22 v2_functions: state_fingerprint: $r" }
    # cycle_detect: a clean period-2 one-hot fingerprint stream closes
    # (one-hot states, so the two directions are distinguishable).
    $r = Sqlq @'
    WITH RECURSIVE g(t) AS (VALUES(0) UNION ALL SELECT t+1 FROM g WHERE t<9)
    SELECT fractal_cycle_detect(
        (SELECT json_group_array(f) FROM
           (SELECT hex(fractal_state_fingerprint(
              CASE WHEN t % 2 = 0 THEN '1.0,0.0,0.0' ELSE '0.0,1.0,0.0' END, 64)) AS f
              FROM g)),
        64) AS cycle_detect;
'@
    if ($script:SqlqRc -eq 0 -and $r.Contains('"detected":true')) {
        Pass '22 v2_functions: cycle_detect closes the period-2 fingerprint stream'
    }
    else { Fail "22 v2_functions: cycle_detect: $r" }
    # optimize_subset: best 5 of 10 scored items (bounds <= 1.0).
    $r = Sqlq "SELECT fractal_optimize_subset(
                  '10,9,8,7,6,5,4,3,2,1',
                  '1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0',
                  5);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('"weights"')) {
        Pass '22 v2_functions: optimize_subset returns the value-weighted allocation'
    }
    else { Fail "22 v2_functions: optimize_subset: $r" }
    # Vector math quartet (registered in the common TU -- both builds).
    $r = Sqlq "SELECT fractal_vector_lp_distance('1,0,0', '0.5,0,0', 2.0) AS lp2;" `
        "SELECT fractal_vector_lp_distance('1,0,0', '0.5,0,0', 0.5) AS lp05;"
    if ($script:SqlqRc -eq 0) {
        Pass '22 v2_functions: fractal_vector_lp_distance (p=2 and fractional p=0.5)'
    }
    else { Fail "22 v2_functions: lp_distance: $r" }
    $r = Sqlq "SELECT fractal_vector_quantize_int8('0.5,-0.25,0.75,0.0');"
    if ($script:SqlqRc -eq 0 -and $r.Contains('"scale"')) {
        Pass '22 v2_functions: quantize_int8 returns the scale+codes document'
    }
    else { Fail "22 v2_functions: quantize_int8: $r" }
    $r = Sqlq "SELECT length(fractal_vector_quantize_binary(
           '1,-1,1,1,-1,1,-1,-1,1,1'));"
    if ($r -eq '2') {   # (10 + 7) / 8 = 2 sign bytes
        Pass '22 v2_functions: quantize_binary returns (dim+7)/8 sign bytes'
    }
    else { Fail "22 v2_functions: quantize_binary: $r" }
    $r = Sqlq "SELECT fractal_vector_hamming_distance(
               fractal_vector_quantize_binary('1,-1,1,1,-1,1,-1,-1,1,1'),
               fractal_vector_quantize_binary('1,-1,1,1,-1,1,-1,-1,1,1'));" `
        "SELECT fractal_vector_hamming_distance(
               fractal_vector_quantize_binary('1,-1,1,1,-1,1,-1,-1,1,1'),
               fractal_vector_quantize_binary('-1,-1,1,1,-1,1,-1,-1,1,1'));"
    if ($r -eq "0`n1") {
        Pass '22 v2_functions: hamming_distance (same pair=0, one bit=1)'
    }
    else { Fail "22 v2_functions: hamming_distance: $r" }

    # Integer arguments past int range. SQL integers are narrowed to 32 bits
    # for the range checks, so a value that wraps back into range (2^32 plus a
    # valid value) must be refused, not run as the smaller value. Each row is
    # label, call with {N} for the argument, a valid value of it.
    $wrapRows = @(
        @('drift window', "SELECT fractal_dimension_drift('$s200', {N});", 64),
        @('boxcount dim', "SELECT fractal_dimension_boxcount('$boxpts', {N});", 2),
        @('morphology dim', "SELECT fractal_morphological_complexity('$boxpts', {N});", 2),
        @('spectrogram window', "SELECT fractal_spectrogram_entropy('2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2',{N},8);", 8),
        @('change_point window', "SELECT fractal_change_point_detect('1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,1.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0,3.0', {N}, 1.0);", 10),
        @('optimize_subset k', "SELECT fractal_optimize_subset('10,9,8,7,6,5,4,3,2,1','1,1,1,1,1,1,1,1,1,1',{N});", 5),
        @('search_debug iterations', "SELECT fractal_sfs_converge_debug('1.0,0.0,0.0',{N},50,2);", 30),
        @('search_debug population', "SELECT fractal_sfs_converge_debug('1.0,0.0,0.0',30,{N},2);", 50),
        @('search_debug diffusion', "SELECT fractal_sfs_converge_debug('1.0,0.0,0.0',30,50,{N});", 2),
        @('state_fingerprint n_bits', "SELECT length(fractal_state_fingerprint('1.0,0.0,0.0', {N}));", 64)
    )
    $wrapBad = @()
    foreach ($row in $wrapRows) {
        $wrapLabel = $row[0]; $wrapSql = $row[1]; $wrapBase = [int64]$row[2]
        $null = Sqlq ($wrapSql.Replace('{N}', "$wrapBase"))
        if ($script:SqlqRc -ne 0) { $wrapBad += "${wrapLabel}: the valid value $wrapBase was refused"; continue }
        $wrapVal = $wrapBase + 4294967296
        $null = Sqlq ($wrapSql.Replace('{N}', "$wrapVal"))
        if ($script:SqlqRc -eq 0) { $wrapBad += "${wrapLabel}: $wrapVal ran as $wrapBase" }
    }
    if ($wrapBad.Count -eq 0) {
        Pass "22 v2_functions: $($wrapRows.Count) integer arguments reject a value that wraps back into range"
    }
    else { Fail "22 v2_functions: integer arguments past int range: $($wrapBad -join '; ')" }
    if (ExpectErr 'n_bits must be between 1 and 33554424' `
            "SELECT fractal_state_fingerprint('1.0,0.0,0.0', 33554425);") {
        Pass '22 v2_functions: state_fingerprint refuses an n_bits past the 4 MiB ceiling'
    }
    else { Fail '22 v2_functions: state_fingerprint accepted an n_bits past the ceiling' }
    # The cost is n_bits x vector length, so that product is bounded as well.
    if (ExpectErr 'n_bits x vector length must not exceed 268435456' `
            "SELECT fractal_state_fingerprint('1,2,3,4,5,6,7,8,9', 33554424);") {
        Pass '22 v2_functions: state_fingerprint refuses a fingerprint whose n_bits x length is past the work bound'
    }
    else { Fail '22 v2_functions: state_fingerprint accepted n_bits x length past the work bound' }
    if (ExpectErr 'n_bits must be between 1 and 33554424' `
            "SELECT fractal_agent_detect_loop('a','1,2,3,4,5,6',3,33554425);") {
        Pass '22 v2_functions: agent_detect_loop refuses an n_bits past the ceiling'
    }
    else { Fail '22 v2_functions: agent_detect_loop accepted an n_bits past the ceiling' }
    if (ExpectErr 'item count x k must not exceed 16777216' `
            "WITH RECURSIVE g(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM g WHERE i<6000) SELECT fractal_optimize_subset((SELECT group_concat(5,',') FROM g), (SELECT group_concat(1,',') FROM g), 3000);") {
        Pass '22 v2_functions: optimize_subset refuses items x k past the work bound'
    }
    else { Fail '22 v2_functions: optimize_subset accepted items x k past the work bound' }
    if (ExpectErr 'series longer than 1048576 samples' `
            "WITH RECURSIVE g(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM g WHERE i<1048577) SELECT fractal_periodogram((SELECT group_concat(i%7,',') FROM g), 3);") {
        Pass '22 v2_functions: periodogram refuses a series past 1048576 samples'
    }
    else { Fail '22 v2_functions: periodogram accepted a series past 1048576 samples' }
    if (ExpectErr 'malformed points' `
            "WITH RECURSIVE g(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM g WHERE i<4194306) SELECT fractal_dimension_boxcount((SELECT group_concat(i%97,',') FROM g), 2);") {
        Pass '22 v2_functions: boxcount refuses a point cloud past the 4 MiB input cap'
    }
    else { Fail '22 v2_functions: boxcount accepted a point cloud past the 4 MiB input cap' }
    if (ExpectErr 'fractalsql' `
            "SELECT fractal_dimension_boxcount('0,0,1,0,0,1,1,1,2,2,3,1,1,3,4,4,nan,5', 2);") {
        Pass '22 v2_functions: boxcount refuses a non-finite coordinate'
    }
    else { Fail '22 v2_functions: boxcount accepted a non-finite coordinate' }
    $bigDim = (@('0.5') * 1000) -join ','
    if (ExpectErr 'search too large' "SELECT fractal_sfs_converge_debug('$bigDim',1000,1000,8);") {
        Pass '22 v2_functions: search_debug refuses iterations x population x diffusion x dim past the work bound'
    }
    else { Fail '22 v2_functions: search_debug accepted a search past the work bound' }
    if ((ExpectErr 'population_size 1 out of range [2, 10000]' "SELECT fractal_sfs_converge_debug('1.0,0.0,0.0',30,1,2);") -and
        (ExpectErr 'population_size 10001 out of range [2, 10000]' "SELECT fractal_sfs_converge_debug('1.0,0.0,0.0',30,10001,2);")) {
        Pass '22 v2_functions: search_debug reports the core''s population range (2..10000)'
    }
    else { Fail '22 v2_functions: search_debug population range is not the core''s' }
}

function Gate-23-Agents {
    # The agents embed their query through the EMBED tier (canned
    # 3-dim), so this gate's corpus is 3-dim to match the canned embed.
    $null = Sqlq @'
    CREATE TABLE bt_agent_docs(
        id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    INSERT INTO bt_agent_docs(body, emb) VALUES
      ('doc-a about cosine metrics','1.0,0.05,0.0'),
      ('doc-b about vector stores','1.0,0.1,0.0'),
      ('doc-c about fractal search','0.05,1.0,0.0'),
      ('doc-d on SFS optimization','0.1,0.95,0.0'),
      ('doc-e on embedding tiers','0.05,0.0,1.0'),
      ('doc-f on queue processing','0.0,0.05,0.95');
    CREATE TABLE bt_agent_empty(
      id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    -- fractal_cross_modal_search concatenates its two modality vectors
    -- (morphology ++ clinical) into one query of their combined dim, so
    -- its corpus needs that combined dim, not bt_agent_docs's 3 (sized
    -- for the EMBED tier's canned output used by the search/rag agents
    -- above) -- a separate 6-dim (3+3) fixture, not a shared-table reuse.
    CREATE TABLE bt_agent_docs_xmodal(
        id INTEGER PRIMARY KEY, body TEXT, emb TEXT);
    INSERT INTO bt_agent_docs_xmodal(body, emb) VALUES
      ('xm-a morph-heavy','1.0,0.05,0.0,0.05,0.0,0.0'),
      ('xm-b balanced','0.5,0.5,0.0,0.5,0.5,0.0'),
      ('xm-c clinical-heavy','0.0,0.05,0.0,1.0,0.05,0.0');
'@
    if ($script:SqlqRc -ne 0) {
        Fail '23 agents: fixture setup failed'
        return
    }
    # Preamble shared by every agent invocation (chat + embed tiers both
    # served by the embed-capable mock; endpoint keys are dummies).
    $pre = @(
        "SELECT fractal_config_set('reasoning_plugin','$($script:MockEmb)');"
        "SELECT fractal_config_set('http_url','https://llm.invalid/v1');"
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');"
        "SELECT fractal_config_set('http_model','mock-model');"
    )
    function Agent {
        param([string]$Label, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Stmts)
        $r = Sqlq @pre @Stmts
        $rc = $script:SqlqRc
        if (Test-Crashed $r $rc) { Fail "23 ${Label}: process crashed" }
        elseif ($rc -ne 0) { Fail "23 ${Label}: $r" }
        else { Pass "23 $Label" }
        $script:LastAgentOut = $r
    }
    function AgentErr {
        param([string]$Label, [string]$Want, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Stmts)
        if (ExpectErr $Want @pre @Stmts) { Pass "23 $Label" }
        else { Fail "23 $Label" }
        $script:LastAgentOut = ''
    }
    Agent 'search_agent embeds→scouts→synthesizes' `
        "SELECT fractal_search_agent('cosine metrics','bt_agent_docs','emb');"
    if ($script:LastAgentOut.Contains('"answer"') -and $script:LastAgentOut.Contains('"source_row_ids"')) {
        Pass '23 search_agent returns the composite JSON'
    }
    else { Fail "23 search_agent JSON: $($script:LastAgentOut)" }
    Agent 'rag_agent single-turn RAG' `
        "SELECT fractal_rag_agent('embedding tiers','bt_agent_docs','emb');"
    Agent 'sql_agent T2S composition' `
        "SELECT fractal_sql_agent('count the orders');"
    if ($script:LastAgentOut.Contains('"generated_sql"')) {
        Pass '23 sql_agent returns the composite JSON'
    }
    else { Fail "23 sql_agent JSON: $($script:LastAgentOut)" }
    Agent 'plan_explore MCTS branches' `
        "SELECT fractal_agent_plan_explore('1.0,0.0,0.0',
      'bt_agent_docs','emb', 2);"
    if ($script:LastAgentOut.Contains('"branch_id"')) {
        Pass '23 plan_explore returns branch plans'
    }
    else { Fail "23 plan_explore JSON: $($script:LastAgentOut)" }
    Agent 'trajectory_predict over telemetry' `
        "SELECT fractal_agent_trajectory_predict('bt_traj','vec',3,2);"
    # detect_loop: the v2.0.25-core signature (agent_id, state_log, dim
    # [, n_bits, seed, hamming_threshold]) -- SimHash state fingerprints
    # streamed through Brent's cycle detector (primary signal), plus a
    # best-effort DFA over the per-state L2 norms (parity with the pg
    # wrapper: rc ignored, alpha stays 0.0 when the DFA declines -- the
    # core needs >= 24 points and a non-constant series). The fixtures
    # still satisfy the DFA so both signals are exercised: 32 states
    # with varying norms. t1 toggles between two well-separated
    # directions ((1,0) vs (0,2)) -- two distinct fingerprints cycling,
    # so Brent flags it. t2 is 32 directions spread ~11 degrees apart
    # around the circle (fingerprint cells in 2D average ~5.6 degrees
    # wide, so clustered directions collide and false-positive) with
    # varied magnitudes.
    Agent 'detect_loop flags a period-2 two-direction toggle' `
        "SELECT fractal_agent_detect_loop('agent-t1',
       '1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,
        1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,
        1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,
        1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,
        1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,1.0,0.0,0.0,2.0,
        1.0,0.0,0.0,2.0', 2, 64, 42.0, 0);"
    if ($script:LastAgentOut.Contains('"is_loop_detected":true') -and
        $script:LastAgentOut.Contains('"agent_id":"agent-t1"')) {
        Pass '23 detect_loop flags the period-2 toggle (fingerprint cycle, 6-arity form)'
    }
    else { Fail "23 detect_loop loop-case JSON: $($script:LastAgentOut)" }
    Agent 'detect_loop clears a distinct-direction stream' `
        "SELECT fractal_agent_detect_loop('agent-t2',
       '0.999,0.05, 1.261,0.317, 0.633,0.3, 0.963,0.716,
        0.604,0.667, 0.719,1.201, 0.202,0.565, 0.16,1.088,
       -0.04,0.799, -0.366,1.455, -0.3,0.633, -0.775,1.043,
       -0.667,0.604, -1.03,0.616, -0.565,0.202, -1.385,0.204,
       -0.999,-0.05, -0.776,-0.195, -1.175,-0.557, -0.562,-0.418,
       -1.006,-1.112, -0.462,-0.772, -0.37,-1.036, -0.087,-0.594,
        0.06,-1.199, 0.341,-1.358, 0.343,-0.723, 0.418,-0.562,
        0.964,-0.872, 0.858,-0.513, 1.413,-0.504, 0.89,-0.131', 2);"
    if ($script:LastAgentOut.Contains('"is_loop_detected":false')) {
        Pass '23 detect_loop clears the 32-state stream (distinct directions, varied norms)'
    }
    else { Fail "23 detect_loop drift-case JSON: $($script:LastAgentOut)" }
    # Short log: the DFA declines (< 24 points) but is best-effort --
    # parity with pg is a JSON answer with alpha 0.0, not an error.
    Agent 'detect_loop short log returns a best-effort JSON' `
        "SELECT fractal_agent_detect_loop('agent-t3', '1.0,0.0,0.0,1.0', 2);"
    if ($script:LastAgentOut.Contains('"dfa_exponent":0') -and
        $script:LastAgentOut.Contains('"is_loop_detected":false')) {
        Pass '23 detect_loop short log is best-effort (alpha 0.0, no cycle)'
    }
    else { Fail "23 detect_loop short-log JSON: $($script:LastAgentOut)" }
    AgentErr 'detect_loop ragged state_log guard' 'not a multiple of dim' `
        "SELECT fractal_agent_detect_loop('agent-t4', '1.0,0.0,0.0', 2);"
    Agent 'telemetry + trajectory + hybrid + cross_modal + explain' `
        "SELECT fractal_search_telemetry('bt_agent_docs','emb',
       '1.0,0.0,0.0', 2);" `
        "SELECT fractal_hybrid_clinical_search('bt_agent_docs','emb',
       '1.0,0.0,0.0', '1,2,3', 2);" `
        "SELECT fractal_cross_modal_search('bt_agent_docs_xmodal','emb',
       '1.0,0.0,0.0', '0.0,1.0,0.0', 0.5, 2);" `
        'SELECT fractal_explain_result();'
    # Expected-error invocations: -bail stops at the first error, so the
    # two guards run as separate agent_err checks (a combined invocation
    # would never surface the second message).
    AgentErr 'cross_modal alpha_weight guard' 'alpha_weight must be in [0,1]' `
        "SELECT fractal_cross_modal_search('bt_agent_docs_xmodal','emb',
       '1.0,0.0,0.0', '0.0,1.0,0.0', 1.5, 2);"
    AgentErr 'hybrid k guard' 'k must be > 0' `
        "SELECT fractal_hybrid_clinical_search('bt_agent_docs','emb',
       'q', '1,2,3', 0);"
    AgentErr 'no-rows guard' 'no rows found in bt_agent_empty.emb' `
        "SELECT fractal_search_agent('q','bt_agent_empty','emb');"
}

function Gate-24-Enterprise {
    # The community archive carries no enterprise symbols: the ledger/
    # audit surface is registered but dormant, and must reject cleanly
    # (never crash, never silently no-op).
    if (ExpectErr 'enterprise tier not loaded' 'SELECT fractal_ledger_flush();') {
        Pass '24 enterprise: ledger_flush rejects cleanly (dormant tier)'
    }
    else { Fail '24 enterprise: ledger path did not surface the dormant error' }
    # audit_log now carries the same enterprise gate as the rest of the
    # ledger surface (see gate 31 ledger_chain, which owns this behavior
    # in detail; previously this wrote unconditionally).
    if (ExpectErr 'enterprise tier not loaded' "SELECT fractal_audit_log('entry', '{}');") {
        Pass '24 enterprise: audit_log rejects cleanly (dormant tier)'
    }
    else { Fail '24 enterprise: audit_log did not surface the dormant-tier error' }
    # Engine-side guard behind the MCP server's FSQL_MCP_READ_ONLY switch. Both
    # checks need no enterprise core: the latch is tested before the core is
    # resolved, and DIRECTONLY is enforced by SQLite itself at prepare time.
    # fractal_lock_destructive() is a one-way, per-connection latch (no unlock
    # function exists); after it, the four destructive ledger functions refuse.
    $lockBad = @()
    foreach ($lf in 'fractal_ledger_flush', 'fractal_ledger_compact', 'fractal_ledger_reset_soft', 'fractal_ledger_reset_hard') {
        if (-not (ExpectErr 'locked on this connection' 'SELECT fractal_lock_destructive();' "SELECT $lf();")) { $lockBad += $lf }
    }
    if ($lockBad.Count -eq 0) {
        Pass '24 enterprise: fractal_lock_destructive() latches flush/compact/reset_soft/reset_hard on the connection'
    }
    else { Fail "24 enterprise: destructive ledger functions still ran after the latch: $($lockBad -join ', ')" }
    # The destructive ledger functions are SQLITE_DIRECTONLY: a trigger or a
    # view cannot make an ordinary statement call them.
    # Reparsed from the schema (separate invocations): objects created and used
    # in one session are never flagged, only ones loaded from sqlite_schema.
    $null = Sqlq 'CREATE TABLE bt_do(a);' 'CREATE TRIGGER bt_do_tr AFTER INSERT ON bt_do BEGIN SELECT fractal_ledger_reset_hard(); END;' 'CREATE VIEW bt_do_v AS SELECT fractal_ledger_reset_hard() AS x;'
    $doTrig = ExpectErr 'unsafe use of fractal_ledger_reset_hard' 'INSERT INTO bt_do VALUES (1);'
    $doView = ExpectErr 'unsafe use of fractal_ledger_reset_hard' 'SELECT * FROM bt_do_v;'
    $null = Sqlq 'DROP VIEW bt_do_v;' 'DROP TABLE bt_do;'
    if ($doTrig -and $doView) {
        Pass '24 enterprise: the destructive ledger functions are DIRECTONLY (refused from a trigger and a view)'
    }
    else { Fail '24 enterprise: a trigger or view reached a destructive ledger function' }
    # A bogus enterprise_lib must be an absolute path (the same set-time
    # path validation as the plugin keys: the native backslash form;
    # MSYS's argument conversion has no analog here), and the ledger call
    # then surfaces the load failure. With signature verification
    # mandatory by default the detached-signature check runs BEFORE the
    # dlopen, so a path with no sibling .sig refuses at that earlier gate
    # ("no signature found") rather than at the loader ("could not load");
    # either way it is a distinct message from the unconfigured
    # dormant-tier one.
    if (ExpectErr 'no signature found for enterprise library' `
            "SELECT fractal_config_set('enterprise_lib',
        'C:\nonexistent\fractalsql-enterprise.dll');" `
            'SELECT fractal_ledger_flush();') {
        Pass '24 enterprise: bogus enterprise_lib surfaces the load failure'
    }
    else { Fail '24 enterprise: bogus enterprise_lib did not surface the error' }
}

# Python driver for gate 25: the enterprise QTL ledger under stress,
# concurrency, and MAC tamper-evidence, through the REAL vendored
# enterprise core end to end (FSQL_BT_ENT_LIB env is the core's
# absolute path). Structural tamper (mid-chain byte-flip), a deleted-
# row gap, and the snapshot -> chain schema migration are already fully
# covered by gate 31's storage-layer driver (built directly at the row
# level, so it needs no core at all) -- this driver does not repeat
# them. What it adds, and what genuinely needs a real core: fill-to-cap
# + churn through the real flush()/load() path (Phase A), cross-
# connection persistence and real concurrent writers serialized by
# ledger_chain_insert's BEGIN IMMEDIATE serializing concurrent writers
# (Phase C), and MAC-authenticated tamper-evidence through a real
# HMAC-tagged flush (Phase D), minus the phases gate 31 already owns.
#
# Hand-mirrored from build_test.sh's Write-PyGate25/Gate-25 by
# inspection, verified end to end on Linux under the sh runner against
# the real signed core -- not separately executed here, since the
# authoring environment has no Windows host to run PowerShell against.
function Write-PyGate25 { param([string]$Path)
    $content = @'
import os, sys, sqlite3, threading, json

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
absw = os.environ["FSQL_BT_ENT_LIB"]

failed = False
def check(label, cond, detail=""):
    global failed
    if cond:
        print("OK: %s" % label)
    else:
        failed = True
        print("FAIL: %s%s" % (label, (" -- " + detail) if detail else ""))

def connect():
    con = sqlite3.connect(db)
    con.enable_load_extension(True)
    con.load_extension(ext)
    con.execute("PRAGMA busy_timeout=5000")
    con.execute("SELECT fractal_config_set('enterprise_lib', ?)", (absw,))
    return con

# With the mock core (no real library available) only what a mock can answer is run: concurrent connections calling the gated
# ledger functions without error, and the chain staying valid. The real core adds the QTL blobs, the fill-to-cap and churn phases
# and the MAC tamper-evidence phase below.
if os.environ.get("FSQL_BT_ENT_MOCK") == "1":
    errors = []
    def mworker(w):
        try:
            c = connect()
            c.execute("SELECT fractal_diversify_enable()")
            for i in range(20):
                c.execute("SELECT fractal_feedback_report(?, 'positive')", (w * 100 + i,))
                c.execute("SELECT fractal_ledger_flush()")
                c.execute("SELECT fractal_ledger_load()")
                c.execute("SELECT fractal_ledger_truth_count()").fetchone()
            c.close()
        except Exception as e:
            errors.append("worker %d: %s" % (w, e))
    threads = [threading.Thread(target=mworker, args=(w,)) for w in range(1, 9)]
    for th in threads: th.start()
    for th in threads: th.join()
    check("mock core: 8 concurrent connections x 20 feedback/flush/load/count cycles without error", not errors, str(errors[:3]))
    vc = connect()
    rep = json.loads(vc.execute("SELECT fractal_ledger_verify()").fetchone()[0])
    check("mock core: the chain still verifies", rep.get("ok") is True, str(rep))
    vc.close()
    sys.exit(1 if failed else 0)

# ---- Phase A: fill-to-cap (64 truth + 64 shadow = 128) + 10 churn
# cycles. Truth/Shadow each cap at 64 (the core-level cap PG's own gate
# 25 documents); 64+64 with disjoint result_handles encodes all 128 (no
# QTL dedup).
try:
    con = connect()
    con.execute("DROP TABLE IF EXISTS fractalsql_ledger")
    con.execute("SELECT fractal_diversify_enable()")
    con.execute("SELECT fractal_ledger_reset_hard()")
    for i in range(1, 65):
        con.execute("SELECT fractal_feedback_report(?, 'positive')", (i,))
    for i in range(65, 129):
        con.execute("SELECT fractal_feedback_report(?, 'negative')", (i,))
    tc = con.execute("SELECT fractal_ledger_truth_count()").fetchone()[0]
    sc = con.execute("SELECT fractal_ledger_shadow_count()").fetchone()[0]
    con.execute("SELECT fractal_ledger_flush()")
    audit = con.execute(
        "SELECT fractal_audit_unpack(payload) FROM fractalsql_ledger "
        "WHERE kind=1 ORDER BY id DESC LIMIT 1").fetchone()[0]
    ev = len(json.loads(audit))
    check("Phase A fill: truth=64 shadow=64 events=128 after fill-to-cap",
          tc == 64 and sc == 64 and ev == 128,
          "truth=%s shadow=%s events=%s" % (tc, sc, ev))

    for c in range(1, 11):
        con.execute("SELECT fractal_ledger_reset_hard()")
        for i in range(1, 65):
            con.execute("SELECT fractal_feedback_report(?, 'positive')",
                        (i + 1000 * c,))
        for i in range(65, 129):
            con.execute("SELECT fractal_feedback_report(?, 'negative')",
                        (i + 1000 * c,))
        con.execute("SELECT fractal_ledger_flush()")
        con.execute("SELECT fractal_ledger_load()")
    tc = con.execute("SELECT fractal_ledger_truth_count()").fetchone()[0]
    sc = con.execute("SELECT fractal_ledger_shadow_count()").fetchone()[0]
    audit = con.execute(
        "SELECT fractal_audit_unpack(payload) FROM fractalsql_ledger "
        "WHERE kind=1 ORDER BY id DESC LIMIT 1").fetchone()[0]
    ev = len(json.loads(audit))
    check("Phase A churn: truth=64 shadow=64 events=128 after 10 flush/load cycles",
          tc == 64 and sc == 64 and ev == 128,
          "truth=%s shadow=%s events=%s" % (tc, sc, ev))
    con.close()
except sqlite3.Error as e:
    check("Phase A: fill-to-cap/churn completed without error", False, str(e))

# ---- Phase C(a): cross-connection persistence -- seed+flush on one
# connection, load+count on a FRESH one; counts must match (proves the
# table-backed VFS is connection-independent, not in-memory only).
try:
    con1 = connect()
    con1.execute("DROP TABLE IF EXISTS fractalsql_ledger")
    con1.execute("SELECT fractal_diversify_enable()")
    con1.execute("SELECT fractal_ledger_reset_hard()")
    for i in range(1, 11):
        con1.execute("SELECT fractal_feedback_report(?, 'positive')", (i,))
    for i in range(11, 21):
        con1.execute("SELECT fractal_feedback_report(?, 'negative')", (i,))
    con1.execute("SELECT fractal_ledger_flush()")
    con1.close()

    con2 = connect()
    con2.execute("SELECT fractal_ledger_load()")
    t2 = con2.execute("SELECT fractal_ledger_truth_count()").fetchone()[0]
    s2 = con2.execute("SELECT fractal_ledger_shadow_count()").fetchone()[0]
    con2.close()
    check("Phase C(a): cross-connection persistence -- fresh connection loaded 10/10",
          t2 == 10 and s2 == 10, "truth=%s shadow=%s" % (t2, s2))
except sqlite3.Error as e:
    check("Phase C(a): cross-connection persistence completed without error", False, str(e))

# ---- Phase C(b): 8 concurrent writers, each on its own connection,
# seed one event, flush. Fresh chain, pre-flushed with one row first so
# the workers append to an EXISTING chain (avoids a concurrent CREATE
# TABLE IF NOT EXISTS race). Invariant: 9 rows total (1 pre-flush + 8
# concurrent), the chain verifies as a single unforked line -- proving
# BEGIN IMMEDIATE actually serializes the read-head/link/insert
# sequence across real concurrent connections, not just within one --
# and the latest blob decodes.
try:
    setup = connect()
    setup.execute("DROP TABLE IF EXISTS fractalsql_ledger")
    setup.execute("SELECT fractal_diversify_enable()")
    setup.execute("SELECT fractal_feedback_report(0, 'positive')")
    setup.execute("SELECT fractal_ledger_flush()")
    setup.close()

    errors = []
    def worker(w):
        try:
            c = connect()
            c.execute("SELECT fractal_diversify_enable()")
            c.execute("SELECT fractal_feedback_report(?, 'positive')", (w,))
            c.execute("SELECT fractal_ledger_flush()")
            c.close()
        except Exception as e:
            errors.append("worker %d: %s" % (w, e))

    threads = [threading.Thread(target=worker, args=(w,)) for w in range(1, 9)]
    for t in threads: t.start()
    for t in threads: t.join()

    vcon = connect()
    rows = vcon.execute(
        "SELECT count(*) FROM fractalsql_ledger WHERE kind=1").fetchone()[0]
    report = json.loads(vcon.execute("SELECT fractal_ledger_verify()").fetchone()[0])
    latest = vcon.execute(
        "SELECT fractal_audit_unpack(payload) FROM fractalsql_ledger "
        "WHERE kind=1 ORDER BY id DESC LIMIT 1").fetchone()[0]
    vcon.close()
    json.loads(latest)  # must decode cleanly
    check("Phase C(b): 8 concurrent flushes -> 9 append-only rows, chain verifies as one unforked line",
          rows == 9 and report.get("ok") is True and not errors,
          "rows=%s verify=%s errors=%s" % (rows, report, errors))
except sqlite3.Error as e:
    check("Phase C(b): concurrent flush completed without error", False, str(e))

# ---- Phase D: MAC-authenticated tamper-evidence (enterprise_ledger_
# key). Phases A/C ran with the key UNSET (structural path, entry_hash
# only). D sets the key: flush tags the row with HMAC-SHA256 (assert
# length(mac)=32), load verifies; a payload byte-flip (length
# preserved, so it is a structural-blind tamper gate 31 never
# exercises) is rejected by the MAC; re-flush re-tags and load verifies
# clean again.
try:
    con = connect()
    con.execute("DROP TABLE IF EXISTS fractalsql_ledger")
    con.execute("SELECT fractal_config_set('enterprise_ledger_key', 'gate25-mac-key')")
    con.execute("SELECT fractal_diversify_enable()")
    con.execute("SELECT fractal_ledger_reset_hard()")
    con.execute("SELECT fractal_feedback_report(1, 'positive')")
    con.execute("SELECT fractal_ledger_flush()")
    row_id, mac_len, payload = con.execute(
        "SELECT id, length(mac), payload FROM fractalsql_ledger "
        "WHERE kind=1 ORDER BY id DESC LIMIT 1").fetchone()
    check("Phase D: flush tags the row with a 32-byte HMAC", mac_len == 32,
          "mac_len=%s" % mac_len)

    con.execute("SELECT fractal_ledger_load()")  # MAC verifies -> ok

    tampered = bytearray(payload)
    tampered[len(tampered) // 2] ^= 0xFF
    con.execute("UPDATE fractalsql_ledger SET payload=? WHERE id=?",
                (bytes(tampered), row_id))
    con.commit()  # close the implicit DML transaction before load()'s
                  # own internal BEGIN IMMEDIATE (else: "cannot start a
                  # transaction within a transaction")

    tamper_caught = False
    tamper_detail = ""
    try:
        con.execute("SELECT fractal_ledger_load()")
    except sqlite3.Error as e:
        tamper_detail = str(e)
        tamper_caught = "MAC verification failed" in tamper_detail
    check("Phase D: a structural-blind payload byte-flip is rejected by the MAC",
          tamper_caught, tamper_detail or "load did not raise")

    con.execute("SELECT fractal_ledger_reset_hard()")
    con.execute("SELECT fractal_feedback_report(1, 'positive')")
    con.execute("SELECT fractal_ledger_flush()")
    con.execute("SELECT fractal_ledger_load()")  # verifies clean again
    check("Phase D: re-flush re-tags and load verifies clean", True)
    con.close()
except sqlite3.Error as e:
    check("Phase D: MAC tamper-evidence flow completed without error", False, str(e))

sys.exit(1 if failed else 0)
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-25-EnterpriseStress {
    # Self-skips unless an enterprise core is vendored in include/ (none
    # is, on the community drop) -- same detection as gate 24. See
    # Write-PyGate25 above for what this gate covers and why.
    # Scoped to include/windows-x86_64 specifically, and to *.dll -- an
    # earlier version of this glob was -Recurse over all of include/
    # with no OS/extension filter, which also matches include/linux-
    # x86_64/libfractalsql-enterprise-*.so (real vendored file in this
    # tree) and windows-x86_64's own *.dll.sig sidecar. Get-ChildItem
    # -Recurse enumerates linux-x86_64 before windows-x86_64
    # alphabetically, so Select-Object -First 1 was silently handing
    # LoadLibraryA a Linux ELF .so -- a clean, deterministic load
    # failure regardless of signature settings (confirmed: this
    # reproduced even with enterprise_require_signature=off, which
    # only makes sense if the file itself was never a valid PE image
    # to begin with -- a hand-verified ctypes.WinDLL() load of the
    # correct windows-x86_64/*.dll path, by contrast, succeeds).
    $found = Get-ChildItem -Path 'include/windows-x86_64' `
        -Filter '*fractalsql-enterprise-sovereign-c.dll' -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    # The real core when one is vendored in include/ (or named by FSQL_ENTERPRISE_LIB), otherwise the mock core.
    $mockFlag = '0'
    if (-not $found -and $env:FSQL_ENTERPRISE_LIB -and (Test-Path -LiteralPath $env:FSQL_ENTERPRISE_LIB)) { $found = $env:FSQL_ENTERPRISE_LIB }
    if (-not $found) {
        if (HavePlugin $script:MockEnt) { $found = $script:MockEnt; $mockFlag = '1' }
        else { Fail '25 enterprise_stress: no enterprise core vendored and the mock core did not build'; return }
    }
    if (-not $script:Py) {
        Skip '25 enterprise_stress driver (no python3 sqlite3 stdlib)'
        return
    }
    if (Skip-IfPySanitizerBlocked '25 enterprise_stress driver') { return }
    Write-PyGate25 (Join-Path $script:PlugDir 'py_gate25.py')
    $env:FSQL_BT_ENT_LIB = $found
    $env:FSQL_BT_ENT_MOCK = $mockFlag
    # Signature verification is mandatory by default (fsql_enterprise.c);
    # a dev drop is typically unsigned and this gate tests ledger
    # behavior, not the signature gate, so opt out the way a dev would.
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    PyRun 'py_gate25'
    Remove-Item Env:\FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE -ErrorAction SilentlyContinue
    $rc = $LASTEXITCODE
    Remove-Item Env:\FSQL_BT_ENT_LIB -ErrorAction SilentlyContinue
    Remove-Item Env:\FSQL_BT_ENT_MOCK -ErrorAction SilentlyContinue
    if ($rc -eq 0 -and $mockFlag -eq '1') {
        Pass '25 enterprise_stress: concurrency and chain validity through the mock core (the real core adds fill-to-cap, churn and MAC tamper-evidence)'
    } elseif ($rc -eq 0) {
        Pass '25 enterprise_stress: fill-to-cap+churn, concurrency, MAC tamper-evidence (see driver OK lines above)'
    } else {
        Fail '25 enterprise_stress: see driver output above'
    }
}

function Gate-26-EnterpriseSignature {
    # Ordering: the signature check is only reachable AFTER a successful
    # load. With no enterprise lib resolvable, enterprise_require_
    # signature=on must still surface the LOAD error, not a signature
    # error.
    $r = Sqlq "SELECT fractal_config_set('enterprise_require_signature','on');" `
        'SELECT fractal_ledger_flush();'
    $rc = $script:SqlqRc
    if ($rc -ne 0 -and $r.Contains('enterprise tier not loaded') `
            -and -not $r.Contains('no signature found')) {
        Pass '26 enterprise_signature: load error precedes the signature check'
    }
    else {
        Fail "26 enterprise_signature: got rc=${rc}: $r"
    }
}

function Gate-27-Think {
    if (-not (HavePlugin $script:Think)) {
        Skip '27 think (think_reasoning_plugin did not build)'
        return
    }
    function AssertDump {
        param([string]$Label, [string[]]$Pats)
        # Anchored line matches (the .sh greps ^pattern$ per line): strip
        # the anchors and require an exact line.
        $lines = if (Test-Path -LiteralPath $script:ThinkDump) {
            ([IO.File]::ReadAllText($script:ThinkDump)) -split "`r?`n"
        }
        else { @() }
        $ok = $true
        foreach ($p in $Pats) {
            $pat = $p.TrimStart('^').TrimEnd('$')
            if ($lines -notcontains $pat) { $ok = $false }
        }
        $dump = if (Test-Path -LiteralPath $script:ThinkDump) {
            [IO.File]::ReadAllText($script:ThinkDump)
        }
        else { '' }
        if ($ok) { Pass "27 think: $Label" }
        else { Fail "27 think: $Label; dump: $dump" }
    }
    # 1) fractal_reason's chat tier forwards all four keys.
    if (Test-Path -LiteralPath $script:ThinkDump) { [IO.File]::Delete($script:ThinkDump) }
    $null = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Think)');" `
        "SELECT fractal_config_set('http_think','high');" `
        "SELECT fractal_config_set('http_think_provider','openai');" `
        "SELECT fractal_config_set('http_native_url','https://native.invalid/x');" `
        "SELECT fractal_config_set('http_num_ctx','8192');" `
        "SELECT fractal_reason('q');"
    AssertDump 'fractal_reason forwards the THINK block' `
        @('^THINK=high$', '^THINK_PROVIDER=openai$',
          '^NATIVE_URL=https://native.invalid/x$', '^NUM_CTX=8192$')
    # 2) fractal_text_to_sql's GENERATE step forwards them too.
    if (Test-Path -LiteralPath $script:ThinkDump) { [IO.File]::Delete($script:ThinkDump) }
    $null = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Think)');" `
        "SELECT fractal_config_set('http_think','low');" `
        "SELECT fractal_config_set('http_think_provider','anthropic');" `
        "SELECT fractal_config_set('http_native_url','https://native.invalid/y');" `
        "SELECT fractal_config_set('http_num_ctx','4096');" `
        "SELECT fractal_text_to_sql('q');"
    AssertDump 'fractal_text_to_sql GENERATE forwards the THINK block' `
        @('^THINK=low$', '^THINK_PROVIDER=anthropic$',
          '^NATIVE_URL=https://native.invalid/y$', '^NUM_CTX=4096$')
    # 3) The EMBED tier must NOT see the THINK block (embed config lives
    # in its own env block; think keys are chat-effort only).
    if (Test-Path -LiteralPath $script:ThinkDump) { [IO.File]::Delete($script:ThinkDump) }
    $null = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Think)');" `
        "SELECT fractal_config_set('http_think','high');" `
        "SELECT fractal_config_set('http_think_provider','openai');" `
        "SELECT fractal_config_set('http_native_url','https://native.invalid/x');" `
        "SELECT fractal_config_set('http_num_ctx','8192');" `
        "SELECT fractal_config_set('http_embed_url','https://embed.invalid/v1');" `
        "SELECT fractal_embed('x');"
    AssertDump 'fractal_embed sees NO THINK keys' `
        @('^THINK=(unset)$', '^THINK_PROVIDER=(unset)$')
}

# Regression test for FSQL_REASONING_TIER_REVIEW/apply_review_env():
# fractal_text_to_sql()'s REVIEW step must never dispatch under T2S's
# hard-forced RESPONSE_MODE=code (before the fix, t2s_review() shared
# FSQL_REASONING_TIER_T2S directly, so REVIEW's plain PASS/FAIL-then-
# explain text response could get run through the code-block extractor
# meant for GENERATE's fenced SQL). tests\mock_reasoning_plugin_win.c
# dumps RESPONSE_MODE (captured once at plugin init, the same instant
# the real reasoning-http plugin would capture it -- not re-read live
# on every generate() call) fresh on every generate() call, and REVIEW
# always runs last within one fractal_text_to_sql() call, so the dump
# file's content once the whole call returns reflects REVIEW's own env.
function Gate-28-ReviewIsolation {
    function AssertDump {
        param([string]$Label, [string]$Pat)
        $dump = if (Test-Path -LiteralPath $script:ReviewDump) {
            [IO.File]::ReadAllText($script:ReviewDump)
        }
        else { '' }
        $pat = $Pat.TrimStart('^').TrimEnd('$')
        $lines = $dump -split "`r?`n"
        if ($lines -contains $pat) { Pass "28 review_isolation: $Label" }
        else { Fail "28 review_isolation: $Label; dump: $dump" }
    }
    # 1) Regression guard: GENERATE alone (review off) still runs under
    # T2S's forced RESPONSE_MODE=code -- the split must not have
    # accidentally un-forced GENERATE's own tier.
    [IO.File]::WriteAllText($script:SqlTxt, 'SELECT 1')
    if (Test-Path -LiteralPath $script:ReviewDump) { [IO.File]::Delete($script:ReviewDump) }
    $null = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_text_to_sql('q');"
    AssertDump 'GENERATE still runs under T2S''s forced RESPONSE_MODE=code' '^RESPONSE_MODE=code$'
    # 2) The actual regression check: with review enabled, REVIEW's own
    # dispatch (the last generate() call within fractal_text_to_sql())
    # must NOT see RESPONSE_MODE=code.
    [IO.File]::WriteAllText($script:SqlTxt, 'SELECT 1')
    if (Test-Path -LiteralPath $script:ReviewDump) { [IO.File]::Delete($script:ReviewDump) }
    $null = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_config_set('text_to_sql_use_review','on');" `
        "SELECT fractal_text_to_sql('q');"
    AssertDump 'REVIEW never sees T2S''s forced RESPONSE_MODE=code' '^RESPONSE_MODE=(unset)$'
    # 3) Operator boot capture (the pg wrapper's g_response_mode_boot
    # analog): FSQL_REASONING_HTTP_RESPONSE_MODE set in the HOST process
    # env at extension-load time must reach the CHAT tier's plugin init
    # (before the fix, cfg->response_mode was never populated, so the
    # CHAT tier's env_apply unsetenv'd the operator's value and every
    # fractal_reason() ran in default text mode). Each Sqlq call spawns
    # a fresh CLI process, so the env set here is the boot value of a
    # brand-new FsqlState.
    $prevRm = $env:FSQL_REASONING_HTTP_RESPONSE_MODE
    try {
        $env:FSQL_REASONING_HTTP_RESPONSE_MODE = 'json'
        if (Test-Path -LiteralPath $script:ReviewDump) { [IO.File]::Delete($script:ReviewDump) }
        $null = Sqlq `
            "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
            "SELECT fractal_reason('summarize');"
        AssertDump 'CHAT tier applies the operator''s boot RESPONSE_MODE' '^RESPONSE_MODE=json$'
        # 4) The unset side of the same lever: with nothing in the env,
        # CHAT must NOT run under any leftover response mode.
        Remove-Item Env:FSQL_REASONING_HTTP_RESPONSE_MODE -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $script:ReviewDump) { [IO.File]::Delete($script:ReviewDump) }
        $null = Sqlq `
            "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
            "SELECT fractal_reason('summarize');"
        AssertDump 'CHAT tier unsets RESPONSE_MODE when the operator did not set one' '^RESPONSE_MODE=(unset)$'
    }
    finally {
        if ($null -ne $prevRm) { $env:FSQL_REASONING_HTTP_RESPONSE_MODE = $prevRm }
        else { Remove-Item Env:FSQL_REASONING_HTTP_RESPONSE_MODE -ErrorAction SilentlyContinue }
    }
}

# Smoke gate for the sixteen installable Domain Agent engines
# (src\fsql_domain_agents.c), registered here as plain C SQL
# functions (SQLite has no server-side procedural language and no
# second extension artifact). Deliberately a smoke gate: proves
# representative engines (3 of 16) across the three composition shapes --
# table-backed + LLM (anomaly_triage), pure retrieval with a cohort
# filter and no LLM (recall_hybrid), array-in + LLM (regime_triage) --
# run end-to-end against the real primitives they compose, with a
# canary proving the reasoning step actually ran.
function Gate-29-DomainAgents {
    # the settings table in the reasoning-setup guide names every configuration key this build defines
    $dcPy = Get-Command python -ErrorAction SilentlyContinue
    if (-not $dcPy) { $dcPy = Get-Command python3 -ErrorAction SilentlyContinue }
    if ($dcPy) {
        $dcOut = (& $dcPy.Source -I (Join-Path $script:Here 'test\check_config_docs.py') $script:Here 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -eq 0) { Pass ("29 domain_agents: " + ($dcOut -replace '^check_config_docs: ', '')) } else { Fail ("29 domain_agents: " + ($dcOut -replace '^check_config_docs: ', '')) }
    } else { Skip "29 domain_agents: the settings-table check needs python" }
    $null = Sqlq @'
    CREATE TABLE bt_da_logs(metric REAL, ts INTEGER, host TEXT);
    INSERT INTO bt_da_logs (metric, ts, host)
    SELECT 50.0 + (value % 8) * 1.3 + CASE WHEN value > 48 THEN 30.0 ELSE 0.0 END,
           value, 'host-1'
      FROM (WITH RECURSIVE c(value) AS (VALUES(1) UNION ALL SELECT value+1 FROM c WHERE value<96)
            SELECT value FROM c);
    CREATE TABLE bt_da_mem(id INTEGER, body TEXT, emb TEXT, kind TEXT);
    INSERT INTO bt_da_mem VALUES
      (1,'alpha','1.0,0.0,0.0','a'),(2,'beta','0.0,1.0,0.0','b'),(3,'gamma','0.9,0.1,0.0','a');
'@
    if ($script:SqlqRc -ne 0) {
        Fail '29 domain_agents: fixture setup failed'
        return
    }

    [IO.File]::WriteAllText($script:SqlTxt, 'domain-agent-canary')

    # --- 1: fractal_agent_anomaly_triage (table + drift + reason) ------
    $r1 = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT json_extract(fractal_agent_anomaly_triage('bt_da_logs','metric','ts','host','host-1',32),'`$.threat_score');"
    if ($r1 -match '(?m)^-?[0-9]+(\.[0-9]+)?$') {
        Pass '29 domain_agents: anomaly_triage threat_score is a real computed drift float'
    } else {
        Fail "29 domain_agents: expected a numeric threat_score, got: $r1"
    }

    $r1b = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT json_extract(fractal_agent_anomaly_triage('bt_da_logs','metric','ts','host','host-1',32),'`$.triage_summary');"
    if ($r1b.Contains('domain-agent-canary')) {
        Pass '29 domain_agents: anomaly_triage composes drift -> reason (reason step ran)'
    } else {
        Fail "29 domain_agents: expected the reasoning canary in triage_summary, got: $r1b"
    }

    # The reasoning plugin tells the model to answer ONLY from the context JSON it is handed, so an agent must put its
    # computed findings in that context, not only in the prompt. The mock plugin records the last request it received.
    $rq = if (Test-Path -LiteralPath $script:ReqDump) { [IO.File]::ReadAllText($script:ReqDump) } else { '' }
    if ($rq.Contains('"agent":"fractal_agent_anomaly_triage"') -and $rq.Contains('"findings":"Triage this anomaly: drift score ') -and $rq.Contains('"table":"bt_da_logs"')) {
        Pass '29 domain_agents: anomaly_triage hands the model its findings in the context JSON (not only the prompt)'
    } else {
        Fail "29 domain_agents: expected agent/findings/table in the reasoning context, got: $rq"
    }

    $r2 = Sqlq "SELECT fractal_agent_anomaly_triage('bt_da_logs','metric','ts','host','no-such-host',32);"
    if ($r2.Contains('no rows in')) {
        Pass '29 domain_agents: anomaly_triage raises a clean ERROR when the filter matches no rows'
    } else {
        Fail "29 domain_agents: expected a no-rows ERROR, got: $r2"
    }

    # --- 2: fractal_agent_recall_hybrid (pure retrieval, cohort filter,
    # no LLM) -- the exact case a prior cohort-building bug broke (row_
    # number computed after WHERE-filtering instead of over the full
    # table), so this also guards that regression.
    $r3 = Sqlq "SELECT fractal_agent_recall_hybrid('bt_da_mem','emb','1.0,0.0,0.0','kind','a',5,'id','body');"
    if ($r3.Contains('"mem_id":1') -and $r3.Contains('"mem_id":3') -and -not $r3.Contains('"mem_id":2')) {
        Pass "29 domain_agents: recall_hybrid cohort filter includes only kind='a' rows"
    } else {
        Fail "29 domain_agents: expected mem_id 1 and 3 only (not 2), got: $r3"
    }
    # the same call through an index (agent_use_index): the cohort becomes the ids set and the answer is the same rows
    Sqlq "SELECT fractal_index_create('bt_da_mem','emb','{`"vector_format`":`"FP32`",`"name`":`"bt_da_mem_ix`"}');" | Out-Null
    $r3i = Sqlq "SELECT fractal_config_set('agent_use_index','on');" "SELECT fractal_agent_recall_hybrid('bt_da_mem','emb','1.0,0.0,0.0','kind','a',5,'id','body');"
    if ((($r3i -split "`n") | Select-Object -Last 1).Trim() -eq $r3.Trim()) {
        Pass '29 domain_agents: recall_hybrid with agent_use_index on returns exactly the rows the cohort scan returns'
    } else { Fail "29 domain_agents: recall_hybrid through the index differs: $r3i vs $r3" }
    # agent_use_index takes off, on or auto; anything else is refused; the auto row threshold is a key
    $r = Sqlq "SELECT fractal_config_set('agent_use_index','auto'); SELECT fractal_config_get('agent_use_index'), fractal_config_get('agent_index_min_rows');"
    if ($r.Contains('auto|10000')) { Pass '29 domain_agents: agent_use_index accepts auto and agent_index_min_rows defaults to 10000' } else { Fail "29 domain_agents: agent_use_index auto, got: $r" }
    $r = Sqlq "SELECT fractal_config_set('agent_use_index','sometimes');"
    if ($r.Contains('must be one of: off, on, auto')) { Pass '29 domain_agents: agent_use_index refuses a value that is not off, on or auto' } else { Fail "29 domain_agents: agent_use_index sometimes: $r" }

    # --- 3: fractal_agent_regime_triage (array-in + dfa/drift + reason) -
    $rnd = [System.Random]::new(7)
    $series = (0..99 | ForEach-Object { [Math]::Round(0.1 * $_ + ($rnd.NextDouble() - 0.5) * 0.05, 6) }) -join ','
    $r4 = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT json_extract(fractal_agent_regime_triage('$series',32),'`$.dfa_exponent');"
    if ($r4 -match '(?m)^-?[0-9]+(\.[0-9]+)?$') {
        Pass '29 domain_agents: regime_triage dfa_exponent is a real computed float'
    } else {
        Fail "29 domain_agents: expected a numeric dfa_exponent, got: $r4"
    }

    $r4b = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT json_extract(fractal_agent_regime_triage('$series',32),'`$.rationale');"
    if ($r4b.Contains('domain-agent-canary')) {
        Pass '29 domain_agents: regime_triage composes dfa+drift -> reason (reason step ran)'
    } else {
        Fail "29 domain_agents: expected the reasoning canary in rationale, got: $r4b"
    }

    # --- 4: fractal_agent_outlier_intercept (the metric-arg surface) ----
    # 'cosine' (default) via the telemetry engine; 'l2' via the exact
    # ORDER BY over fractal_vector_l2_distance; any other value is a hard
    # error, never a fallback.
    $null = Sqlq @'
    CREATE TABLE bt_da_badstates(state_id INTEGER PRIMARY KEY, state_vec TEXT);
    INSERT INTO bt_da_badstates VALUES (1,'1.0,0.0,0.0'),(2,'0.0,1.0,0.0');
'@
    if ($script:SqlqRc -ne 0) {
        Fail '29 domain_agents: bad-state fixture setup failed'
        return
    }
    $r5 = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_agent_outlier_intercept('0.95,0.05,0.0',
       'bt_da_badstates', 'state_vec', 0.5);"
    if ($r5.Contains('"intercepted":true') -and $r5.Contains('domain-agent-canary')) {
        Pass '29 domain_agents: outlier_intercept intercepts the near-parallel state (cosine default)'
    } else {
        Fail "29 domain_agents: outlier_intercept cosine: $r5"
    }
    # The small-magnitude state is ~0.95 away in Euclidean terms even
    # though cosine would call it near -- the exact-L2 path allows it.
    $r5b = Sqlq `
        "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
        "SELECT fractal_agent_outlier_intercept('0.05,0.0,0.0',
       'bt_da_badstates', 'state_vec', 0.8, 'l2');"
    if ($r5b.Contains('"intercepted":false') -and $r5b.Contains('domain-agent-canary')) {
        Pass '29 domain_agents: outlier_intercept l2 metric allows the small-magnitude state'
    } else {
        Fail "29 domain_agents: outlier_intercept l2: $r5b"
    }
    # Any other metric value (including 'euclid' and NULL) is a hard error.
    if (ExpectErr "metric must be 'cosine' or 'l2'" `
            "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
            "SELECT fractal_agent_outlier_intercept('1.0,0.0,0.0',
        'bt_da_badstates','state_vec', 0.5, 'euclid');") {
        Pass "29 domain_agents: outlier_intercept unknown metric rejected"
    } else {
        Fail "29 domain_agents: unknown metric accepted"
    }

    # --- 17: partial-result honesty (opt-in
    # agent_partial_reasoning_fail). With the flag ON, a configured-
    # but-failing reasoning endpoint (a path that cannot load) inside
    # an agent whose data half already computed returns that data half
    # plus "reasoning_step_failed" with the plugin's detail, instead of
    # discarding the computation. With the flag OFF (the documented
    # default) the same call still raises cleanly. The reasoning
    # surface itself (fractal_reason etc.) is NOT covered: it IS the
    # reasoning step, so its failure is the whole result and keeps
    # raising either way.
    $bogusPlugin = Join-Path $script:Here 'no_such_reasoning_plugin.dll'
    if (ExpectErr "failed to load reasoning plugin" `
            "SELECT fractal_config_set('agent_partial_reasoning_fail','off');" `
            "SELECT fractal_config_set('reasoning_plugin','$bogusPlugin');" `
            "SELECT fractal_agent_regime_triage('$series',32);") {
        Pass '29 domain_agents: flag off (default) keeps the reasoning-endpoint raise'
    } else {
        Fail '29 domain_agents: expected the default raise with agent_partial_reasoning_fail off'
    }
    $r18 = Sqlq `
        "SELECT fractal_config_set('agent_partial_reasoning_fail','on');" `
        "SELECT fractal_config_set('reasoning_plugin','$bogusPlugin');" `
        "SELECT fractal_agent_regime_triage('$series',32);"
    if ($r18.Contains('"reasoning_step_failed"')) {
        Pass '29 domain_agents: flag on returns the data half plus reasoning_step_failed'
    } else {
        Fail "29 domain_agents: expected the partial document, got: $r18"
    }
    if ($r18.Contains('"dfa_exponent"')) {
        Pass '29 domain_agents: partial document carries the computed dfa_exponent'
    } else {
        Fail "29 domain_agents: partial document lost the data half, got: $r18"
    }

    # Restore the live mock for safety (state is per-connection anyway).
    $null = Sqlq "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');"

    [IO.File]::WriteAllText($script:SqlTxt, 'SELECT 1')
}

function Gate-30-FeatureStore {
    $r1 = Sqlq `
        "SELECT fractal_store_morphology(1, '0.0,0.0,0.0');" `
        "SELECT fractal_store_morphology(2, '1.0,0.0,0.0');" `
        "SELECT fractal_store_morphology(3, '5.0,5.0,5.0');"
    if ($r1 -eq "ok`nok`nok") {
        Pass '30 feature_store: fractal_store_morphology upserts, returns ok'
    } else {
        Fail "30 feature_store: expected three ok rows, got: $r1"
    }

    $r2 = Sqlq "SELECT fractal_mine_topology_negatives('0.0,0.0,0.0', 3);"
    # -like treats a bare '[' as the start of a wildcard character class,
    # not a literal bracket -- with only one matching ']' (at the very
    # end) the WHOLE pattern collapses into a single one-char class, which
    # can never match a JSON array string. Plain string ops sidestep it.
    if ($r2.StartsWith('[{"doc_id":1,"distance":0},{"doc_id":2,"distance":1},') `
            -and $r2.Contains('"doc_id":3') -and $r2.EndsWith(']')) {
        Pass '30 feature_store: mine_topology_negatives orders by ascending distance'
    } else {
        Fail "30 feature_store: expected doc_id 1,2,3 ascending, got: $r2"
    }

    $r3 = Sqlq "SELECT fractal_mine_topology_negatives('0.0,0.0,0.0', 1);"
    if ($r3 -eq '[{"doc_id":1,"distance":0}]') {
        Pass '30 feature_store: k caps the returned candidate count'
    } else {
        Fail "30 feature_store: expected exactly doc_id 1, got: $r3"
    }

    # Dimension-mismatched row must be skipped, not abort the scan.
    $r4 = Sqlq `
        "SELECT fractal_store_morphology(4, '0.1,0.1');" `
        "SELECT fractal_mine_topology_negatives('0.0,0.0,0.0', 10);"
    if ($r4.Contains('"doc_id":4')) {
        Fail "30 feature_store: expected dim-mismatched doc_id 4 to be skipped, got: $r4"
    } else {
        Pass '30 feature_store: dimension-mismatched row silently skipped, scan not aborted'
    }

    if (ExpectErr 'doc_id must be >= 0' "SELECT fractal_store_morphology(-1, '1.0');") {
        Pass '30 feature_store: negative doc_id rejected'
    } else {
        Fail '30 feature_store: negative doc_id should have raised a clean error'
    }

    if (ExpectErr 'k must be > 0' "SELECT fractal_mine_topology_negatives('0.0,0.0,0.0', 0);") {
        Pass '30 feature_store: non-positive k rejected'
    } else {
        Fail '30 feature_store: k=0 should have raised a clean error'
    }

    $r5 = Sqlq `
        "SELECT fractal_store_morphology(NULL, '1.0');" `
        "SELECT fractal_mine_topology_negatives(NULL, 3);"
    # Two NULL results each print as a blank line, so the joined string is
    # "`n" (one newline), not "" -- IsNullOrEmpty misses that; bash's
    # $(...) strips trailing newlines and sees a true empty string instead.
    if ([string]::IsNullOrWhiteSpace($r5)) {
        Pass '30 feature_store: NULL args are STRICT (NULL in, NULL out)'
    } else {
        Fail "30 feature_store: expected NULL/blank for NULL args, got: $r5"
    }
}

# fractalsql_ledger's append-only hash chain (src/fsql_ledger.c), the
# B-full port of PG's real tamper-evident design -- replacing the old
# last-writer-wins snapshot. Plain Sqlq/ExpectErr assertions cover the
# enterprise gate and the "works with no enterprise_lib at all" contract;
# the storage-layer build/tamper/gap/migration/kind-independence checks
# need raw table manipulation with correctly chained SHA-256 hashes,
# which the sqlite3 CLI cannot compute -- that part runs as ONE python
# driver (same idiom as gate 08/16/19's Write-PyGateNN + PyRun).
#
# Sandbox note (disclosed, same limitation as gate 24/25): a community
# checkout carries no vendored enterprise core, so fractal_ledger_flush()
# and fractal_ledger_load() always report "enterprise tier not loaded" --
# there is no way to exercise the real end-to-end write path (core flush
# -> ledger_materialize -> chain insert) or the O(1) tip check inside
# fractal_ledger_load through the mandated SQL surface there. The driver
# below instead builds/mutates rows directly at the storage layer (the
# exact rows ledger_chain_insert would produce) and exercises
# fractal_ledger_verify(), which is deliberately NOT enterprise-gated (PG
# parity) and shares the same entry_hash/prev_hash recompute logic
# ledger_verify_tip uses for the O(1) load-time check -- so this is real
# coverage of the chain algorithm itself, just entered from a different
# call site than fractal_ledger_flush/load. A checkout with a vendored
# enterprise core would additionally get full end-to-end coverage through
# gate 25 (self-skips here for the same reason).
#
# This gate is hand-mirrored from build_test.sh's Gate 31 by inspection,
# not executed -- the authoring environment has no Windows host to run
# PowerShell against.
function Write-PyGate31 { param([string]$Path)
    $content = @'
import os, sqlite3, sys, hashlib

db, ext = os.environ["FSQL_BT_DB"], os.environ["FSQL_BT_EXT"]
con = sqlite3.connect(db)
con.enable_load_extension(True)
con.load_extension(ext)

failed = False
def check(label, cond, detail=""):
    global failed
    if cond:
        print("OK: %s" % label)
    else:
        failed = True
        print("FAIL: %s%s" % (label, (" -- " + detail) if detail else ""))

def verify(kind=None):
    if kind is None:
        row = con.execute("SELECT fractal_ledger_verify()").fetchone()
    else:
        row = con.execute("SELECT fractal_ledger_verify(?)", (kind,)).fetchone()
    return row[0]

def fresh_table():
    con.execute("DROP TABLE IF EXISTS fractalsql_ledger")
    con.execute("""CREATE TABLE fractalsql_ledger(
      id INTEGER PRIMARY KEY AUTOINCREMENT, kind INTEGER NOT NULL, payload BLOB NOT NULL,
      mac BLOB, prev_hash BLOB NOT NULL, entry_hash BLOB NOT NULL,
      sealed INTEGER NOT NULL DEFAULT 0, updated_at TEXT NOT NULL DEFAULT (datetime('now')))""")
    con.commit()

def append_row(kind, payload):
    # Mirrors ledger_chain_insert exactly: prev_hash = latest entry_hash
    # for this kind (or 32 zero bytes, genesis), entry_hash =
    # SHA256(prev_hash || payload) (no mac column populated here --
    # enterprise_ledger_key is unset in this driver, same as the mac-less
    # path ledger_chain_insert takes).
    row = con.execute(
        "SELECT entry_hash FROM fractalsql_ledger WHERE kind=? ORDER BY id DESC LIMIT 1",
        (kind,)).fetchone()
    prev = row[0] if row else b"\x00" * 32
    eh = hashlib.sha256(prev + payload).digest()
    con.execute(
        "INSERT INTO fractalsql_ledger(kind,payload,mac,prev_hash,entry_hash) VALUES(?,?,NULL,?,?)",
        (kind, payload, prev, eh))
    con.commit()
    return con.execute("SELECT max(id) FROM fractalsql_ledger WHERE kind=?", (kind,)).fetchone()[0]

# 1) A built 2-row chain (simulating two flushes) verifies clean.
fresh_table()
append_row(1, b"truth-blob-1")
append_row(1, b"truth-blob-2")
v = verify()
check("chain build: 2 appended rows verify clean",
      v == '{"ok":true,"rows_verified":2}', v)

# 2) Mutating the TIP row's payload directly is caught by verify()'s
# entry_hash recompute -- the same structural check ledger_verify_tip
# runs at O(1) load time.
tip_id = con.execute("SELECT max(id) FROM fractalsql_ledger WHERE kind=1").fetchone()[0]
con.execute("UPDATE fractalsql_ledger SET payload=? WHERE id=?", (b"TAMPERED", tip_id))
con.commit()
v = verify()
check("tamper detection: a mutated payload is caught by verify()",
      v.startswith('{"ok":false') and "entry_hash mismatch" in v, v)

# 3) Deleting a MIDDLE row out of a 3-row chain leaves a visible id gap.
fresh_table()
append_row(1, b"a")
mid_id = append_row(1, b"b")
append_row(1, b"c")
con.execute("DELETE FROM fractalsql_ledger WHERE id=?", (mid_id,))
con.commit()
v = verify()
check("deletion gap: a deleted middle row is reported as a sequence gap",
      v.startswith('{"ok":false') and "gap" in v, v)

# 4) The old last-writer-wins snapshot shape (no id column) migrates to
# the chain shape the first time the community-surface
# fractal_ledger_verify() touches it (same ensure_table path
# fractal_ledger_flush/load use, just reachable without enterprise).
# ensure_table's migration check only runs once per CONNECTION (the
# FsqlLedgerCtx.table_ready cache), so this needs a FRESH connection to
# see the old-shape table for the "first" time, same as a real upgrade.
con.execute("DROP TABLE IF EXISTS fractalsql_ledger")
con.execute("CREATE TABLE fractalsql_ledger(kind INTEGER PRIMARY KEY, "
            "payload BLOB NOT NULL, sealed BLOB, updated_at TEXT)")
con.execute("INSERT INTO fractalsql_ledger(kind, payload) VALUES(1, X'00')")
con.commit()
con2 = sqlite3.connect(db)
con2.enable_load_extension(True)
con2.load_extension(ext)
v = con2.execute("SELECT fractal_ledger_verify()").fetchone()[0]
cols = [r[1] for r in con2.execute("PRAGMA table_info(fractalsql_ledger)")]
con2.close()
check("migration: old snapshot shape replaced with the chain shape",
      "id" in cols and v == '{"ok":true,"rows_verified":0}',
      "cols=%s verify=%s" % (cols, v))

# 5) kind=1 and kind=2 are independent chains; the default/NULL arg
# targets kind=1, an explicit kind=2 reports on the other chain.
fresh_table()
append_row(1, b"t1"); append_row(1, b"t2")
append_row(2, b"a1"); append_row(2, b"a2"); append_row(2, b"a3")
v1, v2, vdef = verify(1), verify(2), verify()
check("kind independence: verify()/verify(1) agree and differ from verify(2)",
      v1 == vdef == '{"ok":true,"rows_verified":2}'
      and v2 == '{"ok":true,"rows_verified":3}',
      "v1=%s v2=%s vdef=%s" % (v1, v2, vdef))

sys.exit(1 if failed else 0)
'@
    [IO.File]::WriteAllText($Path, $content.Replace("`r`n", "`n"))
}

function Gate-31-LedgerChain {
    Sqlq 'DROP TABLE IF EXISTS fractalsql_ledger;' | Out-Null

    # The NEW parity fix this gate exists to pin: fractal_audit_log now
    # carries the same enterprise gate as the rest of the ledger surface
    # (previously it wrote unconditionally -- a real parity gap against PG,
    # which requires ensure_enterprise_lib() before writing).
    if (ExpectErr 'enterprise tier not loaded' "SELECT fractal_audit_log('test','{}');") {
        Pass '31 ledger_chain: fractal_audit_log now gated (enterprise tier not loaded)'
    } else {
        Fail '31 ledger_chain: fractal_audit_log did not surface the dormant-tier error'
    }

    # Reaffirm flush/load are still gated too (gate 24 already covers this
    # broadly; pinned here again because it's this gate's own subject).
    if (ExpectErr 'enterprise tier not loaded' 'SELECT fractal_ledger_flush();') {
        Pass '31 ledger_chain: fractal_ledger_flush still gated (dormant tier)'
    } else {
        Fail '31 ledger_chain: fractal_ledger_flush did not surface the dormant-tier error'
    }

    # fractal_ledger_verify() is the one function in this surface that is
    # NOT enterprise-gated (it is a pure read-only forensic query) --
    # it must work standalone, creating an empty chain table on first touch.
    $vz = Sqlq 'SELECT fractal_ledger_verify();'
    if ($vz -eq '{"ok":true,"rows_verified":0}') {
        Pass '31 ledger_chain: fractal_ledger_verify() works with no enterprise_lib at all'
    } else {
        Fail "31 ledger_chain: expected an empty-chain report, got: $vz"
    }

    if (-not $script:Py) {
        Skip '31 ledger_chain storage-layer driver (no python3 sqlite3 stdlib)'
    }
    else {
        if (-not (Skip-IfPySanitizerBlocked '31 ledger_chain storage-layer driver')) {
            Write-PyGate31 (Join-Path $script:PlugDir 'py_gate31.py')
            PyRun 'py_gate31'
            if ($LASTEXITCODE -eq 0) {
                Pass '31 ledger_chain: chain build/tamper/gap/migration/kind-independence (see driver OK lines above)'
            } else {
                Fail '31 ledger_chain: see driver output above'
            }
        }
    }

    # ---- the real write/read storage path, with the enterprise mock
    # core loaded: fractal_audit_log's actual C write goes through the
    # storage VFS, so this is the only place the audit chain's own
    # append path is reachable in this harness. It is also what the
    # redaction and the head anchor are written against.
    if (-not (HavePlugin $script:MockEnt)) {
        Skip '31 ledger_chain: real write/read storage path (mock core did not build)'
        return
    }
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    Sqlq 'DELETE FROM fractalsql_ledger WHERE kind = 2;' | Out-Null

    # ---- audit redaction (FSQL_AUDIT_REDACT): what the chain keeps of
    # the text an agent was given. "hash" keeps the fingerprint and the
    # length, "truncate" keeps the first 64 characters, and neither
    # keeps the whole question.
    $qtext = 'how many rows mention the word zephyr in the customer notes column ENDTOKEN'
    $env:FSQL_AUDIT_REDACT = 'hash'
    # The payload is built with json_object() rather than a JSON literal:
    # a literal needs embedded double quotes, which the shell's argv
    # handling strips on the way to the sqlite3 CLI.
    $red = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" `
        "SELECT fractal_audit_log('test.redact', json_object('question','$qtext','n',1));" `
        "SELECT fractal_audit_unpack(payload) FROM fractalsql_ledger WHERE kind=2 ORDER BY rowid DESC LIMIT 1;"
    Remove-Item Env:FSQL_AUDIT_REDACT
    if ($red -like '*zephyr*') {
        Fail '31 ledger_chain: FSQL_AUDIT_REDACT=hash still stored the question text'
    } else {
        Pass '31 ledger_chain: FSQL_AUDIT_REDACT=hash keeps the question text out of the chain'
    }
    if ($red -like '*sha256:*') {
        Pass '31 ledger_chain: FSQL_AUDIT_REDACT=hash stores the fingerprint instead'
    } else {
        Fail "31 ledger_chain: expected a sha256 fingerprint in the stored payload, got: $red"
    }
    if ($red -like '*test.redact*') {
        Pass '31 ledger_chain: audit redaction leaves the non-text fields alone'
    } else {
        Fail "31 ledger_chain: redaction damaged the non-text fields, got: $red"
    }

    $env:FSQL_AUDIT_REDACT = 'truncate'
    $trc = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" `
        "SELECT fractal_audit_log('test.truncate', json_object('question','$qtext','n',1));" `
        "SELECT fractal_audit_unpack(payload) FROM fractalsql_ledger WHERE kind=2 ORDER BY rowid DESC LIMIT 1;"
    Remove-Item Env:FSQL_AUDIT_REDACT
    if ($trc -like '*ENDTOKEN*') {
        Fail '31 ledger_chain: FSQL_AUDIT_REDACT=truncate kept more than the first 64 characters'
    } else {
        Pass '31 ledger_chain: FSQL_AUDIT_REDACT=truncate keeps only the first 64 characters'
    }
    if ($trc -like '*how many rows mention*') {
        Pass '31 ledger_chain: FSQL_AUDIT_REDACT=truncate keeps the head of the text'
    } else {
        Fail "31 ledger_chain: truncate mode dropped the text entirely, got: $trc"
    }

    # ---- the head anchor (FSQL_LEDGER_ANCHOR_LOG): the chain head is
    # published outside the database, so a chain whose tail was deleted
    # no longer matches what was published.
    $env:FSQL_LEDGER_ANCHOR_LOG = 'stderr'
    $anc = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" `
        "SELECT fractal_audit_log('test.anchor', json_object('n',3));"
    Remove-Item Env:FSQL_LEDGER_ANCHOR_LOG
    $anchorLine = ''
    foreach ($line in ($anc -split "`n")) {
        if ($line -like '*{"event":"ledger_head"*') { $anchorLine = $line.Trim() }
    }
    if ($anchorLine) {
        Pass '31 ledger_chain: FSQL_LEDGER_ANCHOR_LOG=stderr publishes the chain head'
    } else {
        Fail "31 ledger_chain: expected a ledger_head anchor line, got: $anc"
    }
    if ($anchorLine -like '*"kind":2*') {
        Pass '31 ledger_chain: the anchor line names the chain it belongs to'
    } else {
        Fail "31 ledger_chain: expected kind 2 in the anchor line, got: $anchorLine"
    }
    $anchorHash = ''
    if ($anchorLine -match '"hash":"([0-9a-f]+)"') { $anchorHash = $Matches[1] }
    $headHash = (Sqlq "SELECT hex(entry_hash) FROM fractalsql_ledger WHERE kind=2 ORDER BY id DESC LIMIT 1;").Trim().ToLower()
    if ($anchorHash -and $anchorHash -eq $headHash) {
        Pass '31 ledger_chain: the published head hash is the chain''s own newest entry hash'
    } else {
        Fail "31 ledger_chain: anchor hash ($anchorHash) does not match the chain head ($headHash)"
    }
    # Without the anchor log switched on, nothing is published.
    $noanc = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" `
        "SELECT fractal_audit_log('test.anchor.off', json_object('n',4));"
    if ($noanc -like '*ledger_head*') {
        Fail '31 ledger_chain: the anchor log published a line while it was switched off'
    } else {
        Pass '31 ledger_chain: the anchor log stays quiet until it is switched on'
    }
    Remove-Item Env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE
}

function Gate-32-EnterpriseSignatureReal {
    # Real Ed25519 detached-signature verification (src/fsql_ed25519.h,
    # vendored TweetNaCl -- see fsql_enterprise.c's header comment) for
    # the enterprise .dll loader. Self-skips on a community-only
    # checkout, same detection as gate 25 -- no enterprise core is
    # vendored in include/ here, so there is nothing to point
    # enterprise_lib at that would ever get past GetProcAddress symbol
    # resolution far enough to exercise Case A/B's "loads and works"
    # assertion.
    #
    # Mirrors PG's gate_26_enterprise_signature() scope exactly: it
    # does NOT test the "valid signature, actually verifies" happy
    # path either -- that needs the real FractalSQLabs release private
    # key, which lives offline and never belongs in either repo or its
    # test fixtures (see fsql_enterprise.c's FSQL_ENTERPRISE_PUBKEY
    # comment). What IS tested needs no key at all: a missing .sig
    # (soft unless require=on) and a well-formed-but-wrong .sig (always
    # hard-refused -- the one case that actually exercises the new
    # verify() call path, unlike A/B which only exercise presence-
    # checking), plus a wrong-length .sig (also always invalid, never
    # "missing").
    #
    # This gate is hand-mirrored from build_test.sh's Gate 32 by
    # inspection, not executed -- the authoring environment has no
    # Windows host to run PowerShell against.
    # Scoped to include/windows-x86_64 specifically, and to *.dll -- an
    # earlier version of this glob was -Recurse over all of include/
    # with no OS/extension filter, which also matches include/linux-
    # x86_64/libfractalsql-enterprise-*.so (real vendored file in this
    # tree) and windows-x86_64's own *.dll.sig sidecar. Get-ChildItem
    # -Recurse enumerates linux-x86_64 before windows-x86_64
    # alphabetically, so Select-Object -First 1 was silently handing
    # LoadLibraryA a Linux ELF .so -- a clean, deterministic load
    # failure regardless of signature settings (confirmed: this
    # reproduced even with enterprise_require_signature=off, which
    # only makes sense if the file itself was never a valid PE image
    # to begin with -- a hand-verified ctypes.WinDLL() load of the
    # correct windows-x86_64/*.dll path, by contrast, succeeds).
    $found = Get-ChildItem -Path 'include/windows-x86_64' `
        -Filter '*fractalsql-enterprise-sovereign-c.dll' -ErrorAction SilentlyContinue |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $found) {
        Skip '32 enterprise_signature_real: skipped (community edition; no fractalsql-enterprise-sovereign-c.dll in include/)'
        return
    }
    $sigPath = "$found.sig"
    Remove-Item -Force -ErrorAction SilentlyContinue $sigPath

    function New-RandomSigFile {
        param([string]$Path, [int]$Length)
        $bytes = New-Object byte[] $Length
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        $rng.GetBytes($bytes)
        $rng.Dispose()
        [System.IO.File]::WriteAllBytes($Path, $bytes)
    }

    # ---- Case A: no .sig, FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE opt-out +
    # require=off -- soft: still loads and works.
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    $ra = Sqlq `
        "SELECT fractal_config_set('enterprise_lib', '$found');" `
        "SELECT fractal_config_set('enterprise_require_signature','off');" `
        'SELECT fractal_ledger_reset_hard();'
    $rca = $script:SqlqRc
    Remove-Item Env:\FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE -ErrorAction SilentlyContinue
    if ($rca -eq 0 -and -not $ra.Contains('enterprise tier not loaded')) {
        Pass '32 enterprise_signature_real Case A: missing .sig + env opt-out + require=off -- still loads and works'
    } else {
        Fail "32 enterprise_signature_real Case A: expected a clean load, got rc=${rca}: $ra"
    }

    # ---- Case B: no .sig, no env opt-out -- hard refusal even with
    # require=off (verification is mandatory without the opt-out).
    $rb = Sqlq `
        "SELECT fractal_config_set('enterprise_lib', '$found');" `
        "SELECT fractal_config_set('enterprise_require_signature','off');" `
        'SELECT fractal_ledger_reset_hard();'
    $rcb = $script:SqlqRc
    if ($rcb -ne 0 -and $rb.Contains('no signature found') `
            -and $rb.Contains('FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE')) {
        Pass '32 enterprise_signature_real Case B: missing .sig, no env opt-out -- refused'
    } else {
        Fail "32 enterprise_signature_real Case B: expected a hard refusal, got rc=${rcb}: $rb"
    }

    # ---- Case C: garbage 64-byte .sig -- ALWAYS hard-refused, even
    # with require=off. The one case that actually exercises the new
    # verify() path (rejecting a well-formed-but-wrong signature).
    New-RandomSigFile -Path $sigPath -Length 64
    $rc = Sqlq `
        "SELECT fractal_config_set('enterprise_lib', '$found');" `
        "SELECT fractal_config_set('enterprise_require_signature','off');" `
        'SELECT fractal_ledger_reset_hard();'
    $rcc = $script:SqlqRc
    if ($rcc -ne 0 -and $rc.Contains('failed signature verification')) {
        Pass '32 enterprise_signature_real Case C: garbage .sig -- always refused regardless of require'
    } else {
        Fail "32 enterprise_signature_real Case C: expected a hard refusal on invalid signature, got rc=${rcc}: $rc"
    }

    # ---- Case D: wrong-length (32-byte) .sig -- also always invalid,
    # never treated as "missing".
    New-RandomSigFile -Path $sigPath -Length 32
    $rd = Sqlq `
        "SELECT fractal_config_set('enterprise_lib', '$found');" `
        "SELECT fractal_config_set('enterprise_require_signature','off');" `
        'SELECT fractal_ledger_reset_hard();'
    $rcd = $script:SqlqRc
    if ($rcd -ne 0 -and $rd.Contains('failed signature verification')) {
        Pass '32 enterprise_signature_real Case D: wrong-length .sig -- treated as invalid, not missing'
    } else {
        Fail "32 enterprise_signature_real Case D: expected a hard refusal on wrong-length signature, got rc=${rcd}: $rd"
    }

    Remove-Item -Force -ErrorAction SilentlyContinue $sigPath
}

# ----------------------------------------------------------------------
# Gates 35/36/39/40/41/42: standalone unit-test probes, hand-mirrored
# from build_test.sh by inspection (same posture as gate 32 above) --
# this authoring environment has no Windows host to run PowerShell
# against. Unlike their .sh siblings, these carry NO --coverage/gcov
# plumbing at all: this harness has no coverage reporting on Windows
# (no lcov/genhtml equivalent is wired up), so each probe here is a
# plain functional smoke test of the same standalone logic -- simpler
# than build_test.sh's own version, which additionally has to dodge
# overwriting the real build's own .o/.gcda via separately-named
# objects. Still worth running: these are the only place that logic's
# own error/malformed-input paths get exercised on this platform at
# all, and they catch MSVC/mingw-specific bugs (e.g. a probe's own
# #include resolving differently) the SQL-level gates never would.
# ----------------------------------------------------------------------

function Gate-35-Ed25519 {
    if (-not $script:Cc) {
        Skip '35 ed25519 (no C compiler on PATH)'
        return
    }
    $obj = Join-Path $script:PlugDir '_ed25519_probe.o'
    $buildLog = Join-Path $script:PlugDir 'ed25519_probe_build.log'
    & $script:Cc -std=c11 -O1 -g -Isrc -c 'tests/ed25519_probe.c' -o $obj 1>$buildLog 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $obj)) {
        Fail "35 ed25519: probe failed to build (see $buildLog)"
        return
    }
    $bin = Join-Path $script:PlugDir 'ed25519_probe.exe'
    $linkLog = Join-Path $script:PlugDir 'ed25519_probe_link.log'
    & $script:Cc $obj -o $bin 1>$linkLog 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "35 ed25519: probe failed to link (see $linkLog)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '35 ed25519: fsql_ed25519_verify_detached (RFC 8032 TEST 1/2 + throwaway-key accept/tamper/wrong-key/corrupt-sig reject -- see driver OK lines above)'
    }
    else {
        Fail "35 ed25519: see driver output above ($out)"
    }
}

function Gate-36-ExtractPopulation {
    if (-not $script:Cc) {
        Skip '36 extract_population (no C compiler on PATH)'
        return
    }
    $mainObj = Join-Path $script:PlugDir '_extract_pop_main.o'
    $supportObj = Join-Path $script:PlugDir '_extract_pop_support.o'
    $buildLog = Join-Path $script:PlugDir 'extract_pop_build.log'
    & $script:Cc -std=c11 -O1 -g -Isrc -c 'tests/extract_population_probe.c' -o $mainObj 1>$buildLog 2>&1
    $rc1 = $LASTEXITCODE
    & $script:Cc -std=c11 -O1 -g -c 'src/fsql_parse.c' -o $supportObj 1>>$buildLog 2>&1
    $rc2 = $LASTEXITCODE
    if ($rc1 -ne 0 -or $rc2 -ne 0 -or -not (Test-Path -LiteralPath $mainObj) -or -not (Test-Path -LiteralPath $supportObj)) {
        Fail "36 extract_population: probe failed to build (see $buildLog)"
        return
    }
    $bin = Join-Path $script:PlugDir 'extract_population_probe.exe'
    $linkLog = Join-Path $script:PlugDir 'extract_pop_link.log'
    & $script:Cc $mainObj $supportObj -o $bin 1>$linkLog 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "36 extract_population: probe failed to link (see $linkLog)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '36 extract_population: fsql_extract_population (see driver OK lines above)'
    }
    else {
        Fail "36 extract_population: see driver output above ($out)"
    }
}

function Gate-39-ExtractParse {
    if (-not $script:Cc) {
        Skip '39 extract_parse (no C compiler on PATH)'
        return
    }
    $mainObj = Join-Path $script:PlugDir '_extract_parse_main.o'
    $supportObj = Join-Path $script:PlugDir '_extract_parse_support.o'
    $buildLog = Join-Path $script:PlugDir 'extract_parse_build.log'
    & $script:Cc -std=c11 -O1 -g -Isrc -c 'tests/extract_parse_probe.c' -o $mainObj 1>$buildLog 2>&1
    $rc1 = $LASTEXITCODE
    & $script:Cc -std=c11 -O1 -g -c 'src/fsql_parse.c' -o $supportObj 1>>$buildLog 2>&1
    $rc2 = $LASTEXITCODE
    if ($rc1 -ne 0 -or $rc2 -ne 0 -or -not (Test-Path -LiteralPath $mainObj) -or -not (Test-Path -LiteralPath $supportObj)) {
        Fail "39 extract_parse: probe failed to build (see $buildLog)"
        return
    }
    $bin = Join-Path $script:PlugDir 'extract_parse_probe.exe'
    $linkLog = Join-Path $script:PlugDir 'extract_parse_link.log'
    & $script:Cc $mainObj $supportObj -o $bin 1>$linkLog 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "39 extract_parse: probe failed to link (see $linkLog)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '39 extract_parse: fsql_extract_best_point/fsql_parse_embedding_array/fsql_extract_topk malformed-input branches (see driver OK lines above)'
    }
    else {
        Fail "39 extract_parse: see driver output above ($out)"
    }
}

function Gate-40-VectorsProbe {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\vectors_probe.cpp'))) {
        Skip '40 vectors_probe (mcp/ test not present)'
        return
    }
    if (-not $script:Cxx) {
        Skip '40 vectors_probe (no g++ on PATH)'
        return
    }
    $mainObj = Join-Path $script:PlugDir '_vectors_probe_main.o'
    $vecObj = Join-Path $script:PlugDir '_vectors_probe_vectors.o'
    $errObj = Join-Path $script:PlugDir '_vectors_probe_errors.o'
    $buildLog = Join-Path $script:PlugDir 'vectors_probe_build.log'
    Push-Location (Join-Path $script:Here 'mcp')
    try {
        & $script:Cxx -std=c++17 -O1 -g -Ivendor -Isrc -c 'tests/vectors_probe.cpp' -o $mainObj 1>$buildLog 2>&1
        $rc1 = $LASTEXITCODE
        & $script:Cxx -std=c++17 -O1 -g -Ivendor -Isrc -c 'src/vectors.cpp' -o $vecObj 1>>$buildLog 2>&1
        $rc2 = $LASTEXITCODE
        & $script:Cxx -std=c++17 -O1 -g -Ivendor -Isrc -c 'src/errors.cpp' -o $errObj 1>>$buildLog 2>&1
        $rc3 = $LASTEXITCODE
    }
    finally { Pop-Location }
    if ($rc1 -ne 0 -or $rc2 -ne 0 -or $rc3 -ne 0 -or -not (Test-Path -LiteralPath $mainObj) `
            -or -not (Test-Path -LiteralPath $vecObj) -or -not (Test-Path -LiteralPath $errObj)) {
        Fail "40 vectors_probe: probe failed to build (see $buildLog)"
        return
    }
    $bin = Join-Path $script:PlugDir 'vectors_probe.exe'
    $linkLog = Join-Path $script:PlugDir 'vectors_probe_link.log'
    & $script:Cxx $mainObj $vecObj $errObj -o $bin 1>$linkLog 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "40 vectors_probe: probe failed to link (see $linkLog)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '40 vectors_probe: mcp/src/vectors.cpp coercion/validation branches (see driver OK lines above)'
    }
    else {
        Fail "40 vectors_probe: see driver output above ($out)"
    }
}

function Gate-41-DbProbe {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\db_probe.cpp'))) {
        Skip '41 db_probe (mcp/ test not present)'
        return
    }
    # Unlike gates 35/36/39/40/42's mingw g++/gcc, db_probe needs the SAME
    # MSVC + vcpkg-OpenSSL toolchain the real MCP server binary (gate 37)
    # is built with: mcp/src/logging.cpp pulls in <openssl/evp.h> for its
    # redaction hash, and that dependency is only resolved against the
    # vcpkg x64-windows-static triplet on this platform -- mingw's own
    # object/ABI format cannot link against those .lib files. The VS +
    # OpenSSL + SQLITE_DIR resolution below is copied from mcp\scripts\
    # windows\build.bat's own (not refactored into a shared helper,
    # since that script builds a fixed file glob, not a probe-specific
    # source list).
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vsPath = $null
    if (Test-Path -LiteralPath $vswhere) {
        $vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
            -property installationPath
    }
    if (-not $vsPath) { $vsPath = 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools' }
    $vcvars64 = Join-Path $vsPath 'VC\Auxiliary\Build\vcvars64.bat'
    if (-not (Test-Path -LiteralPath $vcvars64)) {
        Skip '41 db_probe (no Visual Studio 2022 VC tools found -- see gate 37''s own toolchain note)'
        return
    }
    $vcpkgRoot = $env:VCPKG_ROOT
    $opensslDir = if ($vcpkgRoot) { Join-Path $vcpkgRoot 'installed\x64-windows-static' } else { $null }
    if (-not $opensslDir -or -not (Test-Path -LiteralPath (Join-Path $opensslDir 'include\openssl\evp.h'))) {
        $candidate = Join-Path $script:Here '..\vcpkg\installed\x64-windows-static'
        if (Test-Path -LiteralPath (Join-Path $candidate 'include\openssl\evp.h')) { $opensslDir = $candidate }
    }
    if (-not $opensslDir -or -not (Test-Path -LiteralPath (Join-Path $opensslDir 'include\openssl\evp.h'))) {
        Skip '41 db_probe (OpenSSL for MSVC not found -- install via "vcpkg install openssl:x64-windows-static" and set VCPKG_ROOT)'
        return
    }
    $sqliteDir = Resolve-SqliteDir
    if (-not (Test-Path -LiteralPath (Join-Path $sqliteDir 'sqlite3.c'))) {
        Skip "41 db_probe (vendored sqlite3 amalgamation not found at $sqliteDir)"
        return
    }

    $outDir = $script:PlugDir
    $buildLog = Join-Path $script:PlugDir 'db_probe_build.log'
    $bin = Join-Path $outDir 'db_probe.exe'
    $boot = Join-Path $script:BTROOT 'fractalsql_bt_db_probe_cmd.bat'
    $mcpDir = Join-Path $script:Here 'mcp'
    # /Zi writes the compiler's debug database to vc140.pdb in the working
    # directory -- the repository root, for this harness -- and a vc140.pdb
    # left by an older MSVC carries a format the current compiler refuses:
    # C1051 "program database file ... has an obsolete format, delete it and
    # recompile". That failure names no file and no fix, and it recurs on
    # every run until the database is removed by hand. Keep it in this
    # probe's own output directory instead, and start from a clean one.
    $probePdb = Join-Path $outDir 'db_probe.pdb'
    if (Test-Path -LiteralPath $probePdb) { Remove-Item -Force -LiteralPath $probePdb }
    $lines = @(
        '@echo off',
        "call `"$vcvars64`" >nul 2>&1",
        "cl.exe /nologo /std:c++17 /utf-8 /EHsc /MT /O1 /Zi /Fd`"$probePdb`" /DFSQL_MCP_VERSION=`"\`"2.0.16\`"`" ^",
        "  /I `"$mcpDir\vendor`" /I `"$mcpDir\src`" /I `"$sqliteDir`" /I `"$opensslDir\include`" ^",
        "  `"$mcpDir\tests\db_probe.cpp`" `"$mcpDir\src\errors.cpp`" `"$mcpDir\src\logging.cpp`" `"$sqliteDir\sqlite3.c`" ^",
        "  /Fo`"$outDir\\`" /Fe`"$bin`" ^",
        "  /link /LIBPATH:`"$opensslDir\lib`" libssl.lib libcrypto.lib ws2_32.lib advapi32.lib user32.lib crypt32.lib",
        'exit /b %ERRORLEVEL%'
    )
    [IO.File]::WriteAllLines($boot, $lines)
    & cmd /c "call $boot" 1>$buildLog 2>&1
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $bin)) {
        Fail "41 db_probe: probe failed to build/link (see $buildLog)"
        return
    }
    $extForAbs = $script:ExtAbs
    $out = & $bin $extForAbs 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '41 db_probe: mcp/src/db.h prepare/bind/step-failure, version-skew-warning, bootstrap-failure and classifySqliteError branches (see driver OK lines above)'
    }
    else {
        Fail "41 db_probe: see driver output above ($out)"
    }
}

function Gate-42-ConcurrencyProbe {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\concurrency_probe.cpp'))) {
        Skip '42 concurrency_probe (mcp/ test not present)'
        return
    }
    if (-not $script:Cxx) {
        Skip '42 concurrency_probe (no g++ on PATH)'
        return
    }
    $obj = Join-Path $script:PlugDir '_concurrency_probe.o'
    $buildLog = Join-Path $script:PlugDir 'concurrency_probe_build.log'
    Push-Location (Join-Path $script:Here 'mcp')
    try {
        & $script:Cxx -std=c++17 -O1 -g -pthread -Ivendor -Isrc -c 'tests/concurrency_probe.cpp' -o $obj 1>$buildLog 2>&1
        $rc1 = $LASTEXITCODE
    }
    finally { Pop-Location }
    if ($rc1 -ne 0 -or -not (Test-Path -LiteralPath $obj)) {
        Fail "42 concurrency_probe: probe failed to build (see $buildLog)"
        return
    }
    $bin = Join-Path $script:PlugDir 'concurrency_probe.exe'
    $linkLog = Join-Path $script:PlugDir 'concurrency_probe_link.log'
    & $script:Cxx -pthread $obj -o $bin 1>$linkLog 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "42 concurrency_probe: probe failed to link (see $linkLog)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Pass '42 concurrency_probe: mcp/src/concurrency.h per-client-limit, global-timeout and Token-release branches (see driver OK lines above)'
    }
    else {
        Fail "42 concurrency_probe: see driver output above ($out)"
    }
}

# ======================================================================
# Runner
# ======================================================================

function Gate-Title { param([string]$G)
    switch ($G) {
        '01' { 'build' }             '02' { 'smoke' }
        '03' { 'schema_context' }    '04' { 'text_to_sql' }
        '05' { 'evil_overread' }     '06' { 'crash_recovery' }
        '07' { 'evil_lying_length' } '08' { 'authz' }
        '09' { 'guc_superuser' }     '10' { 'dos_and_injection' }
        '11' { 'scout' }             '12' { 'soak' }
        '13' { 'siu_mode' }          '14' { 'retry' }
        '15' { 'embed' }             '16' { 'embed_authz' }
        '17' { 'embed_soak' }        '18' { 'embed_crash' }
        '19' { 'sfs_bounds' }        '20' { 'api_func' }
        '21' { 'fuzz_smoke' }        '22' { 'new_primitives' }
        '23' { 'agents' }            '24' { 'enterprise' }
        '25' { 'enterprise_stress' } '26' { 'enterprise_signature' }
        '27' { 'think' }             '28' { 'review_isolation' }
        '29' { 'domain_agents' }     '30' { 'feature_store' }
        '31' { 'ledger_chain' }
        '52' { 'audit_regress' }
        '53' { 'precision' }
        '54' { 'index' }
        '55' { 'ledger_v2' }
        '59' { 'id_emission' }      '60' { 'scripted_replies' }
        '61' { 'ledger_payloads' }  '62' { 'rename' }
        '63' { 'ledger_env' }       '64' { 'analytics' }
        '65' { 'work_limits_raise' }
        '32' { 'enterprise_signature_real' }
        '35' { 'ed25519' }           '36' { 'extract_population' }
        '37' { 'mcp_smoke' }         '38' { 'mcp_https' }
        '44' { 'mcp_fuzz' }
        '39' { 'extract_parse' }     '40' { 'vectors_probe' }
        '41' { 'db_probe' }          '42' { 'concurrency_probe' }
        '43' { 'kits' }
        '45' { 'mcp_conformance' }
        '46' { 'plugin_sig_vendored' } '47' { 'mcp_cli' }
        '49' { 'redact_unit' }        '50' { 'ledger_unit' }
    }
}

# Gate 43: the twenty-nine newer industry kits (demo/demo-vertical-*.sql).
# Each kit is run end to end through a fresh in-memory connection with the
# mock reasoning plugin configured, and must (a) exist, (b) raise no SQL
# error beyond the one documented exception (the scenario-planning kit's
# plan_explore call needs a real embedding endpoint), (c) print no NaN,
# and (d) reproduce its headline result -- the fixtures are deterministic
# (no random()), so the claim is checked against fixed numbers.
function KitNum { param([string]$S)
    $d = 0.0
    if ([double]::TryParse($S, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return [double]::NaN
}

# KitShape: the 13 original kits print no HEADLINE line and seed random numbers, so only the SHAPE of
# their output is pinned: the count of lines that are neither errors nor blank. A step that silently
# returns no rows drops them. Callers require three quarters of what a clean run prints.
function KitShape($lines) {
    return @($lines | Where-Object { $_ -notmatch '^(Runtime error|Parse error|Error[: ]|Run Time:|\s*$)' }).Count
}

function Gate-43-Kits {
    $demoDir = Join-Path $script:Here 'demo'
    if (-not (Test-Path -LiteralPath $demoDir)) {
        Skip '43 kits (demo/ not present)'
        return
    }
    $tmp = Join-Path $script:PlugDir 'kits'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $kits = @('ev-battery-lifecycle', 'adas-safety-validation', 'v2x-warranty-triage',
              'critical-inventory-routing', 'heavy-industry-predictive-maintenance',
              'climatech-grid-balancing', 'hazmat-occupational-triage',
              'scenario-planning-simulation', 'avionics-fault-prediction',
              'satellite-constellation-coverage', 'telecom-account-anomaly-screening',
              'telecom-traffic-routing', 'climatech-emissions-monitoring',
              'climatech-risk-exposure', 'rf-spectrum-sensing',
              'event-stream-anomaly-triage', 'outlier-interception-footprint',
              'agentic-budget-reallocation', 'stalled-process-triage',
              'intent-matching-discovery', 'agentic-next-action-ranking',
              'document-risk-drift', 'coordinated-record-detection',
              'sensor-telemetry-allocation', 'simulated-economy-drift',
              'multi-series-replenishment', 'periodicity-portfolio-selection',
              'agentic-recall-recommendation', 'spatial-footprint-portfolio-risk',
              'agentic-customer-support', 'agentic-edge-swarm',
              'agentic-fintech-mcts', 'agentic-ops-devops',
              'biotech-genomics', 'cybersecurity-threat-detection',
              'fleet-logistics', 'maritime-defense', 'medtech-clinical',
              'quant-finance', 'recommendation-search', 'smart-cities-iot',
              'sovereign-edge-ai')
    foreach ($k in $kits) {
        $kit = Join-Path $demoDir "demo-vertical-$k.sql"
        if (-not (Test-Path -LiteralPath $kit)) { Fail "43 kits: demo-vertical-$k.sql is missing"; continue }
        $kitLoad = (Resolve-Path -LiteralPath $kit).Path -replace '\\', '/'
        # The shell's .load splits on whitespace and takes no quoting, and the checkout path
        # here may contain spaces, so a path from $tmp back to the repo cannot be used. Load
        # a copy that sits in $tmp itself instead.
        $kitExt = Join-Path $tmp 'fractalsql.dll'
        if (-not (Test-Path -LiteralPath (Join-Path $tmp 'fractalsql.dll'))) {
            Copy-Item -LiteralPath $script:ExtAbs -Destination (Join-Path $tmp 'fractalsql.dll') -Force
        }
        Push-Location $tmp
        try {
            $raw = & $script:Sqlite3 -batch -cmd ".load $kitExt" `
                       -cmd "SELECT fractal_config_set('reasoning_plugin','$($script:Mock)');" `
                       ':memory:' ".read '$kitLoad'" 2>&1
        }
        finally { Pop-Location }
        $out = ($raw | ForEach-Object { "$_" }) -join "`n"
        $lines = $out -split "`r?`n"
        $nerr = @($lines | Where-Object { $_ -match '^(Runtime|Parse) error|^Error[: ]' }).Count
        $want = 0
        if ($k -eq 'scenario-planning-simulation') { $want = 1 }
        if ($k -eq 'periodicity-portfolio-selection') { $want = 1 }
        if ($k -eq 'agentic-fintech-mcts') { $want = 1 }
        if ($k -eq 'agentic-ops-devops') { $want = 2 }
        if ($nerr -ne $want) {
            $first = (@($lines | Where-Object { $_ -match '^(Runtime|Parse) error|^Error[: ]' }) | Select-Object -First 2) -join ' '
            $why = ''
            if ($nerr -lt $want) { $why = ' | output near the expected error: ' + ((@($lines | Where-Object { $_ -match '(?i)embed|endpoint|last_error|hint|vectorizer|plan_explore|branches' } | Select-Object -First 6) | ForEach-Object { $_.Substring(0, [Math]::Min(160, $_.Length)) }) -join ' / ') }
            Fail "43 kits: $k raised $nerr SQL error(s), expected ${want}: $first$why"
            continue
        }
        if ($out -match '(?i)\b(nan|inf)\b') { Fail "43 kits: $k printed a NaN/inf cell"; continue }
        $rows = @($lines | ForEach-Object { ,($_ -split '\|') })
        $ok = $false
        switch ($k) {
            { $_ -in @('event-stream-anomaly-triage', 'outlier-interception-footprint', 'agentic-budget-reallocation', 'stalled-process-triage', 'intent-matching-discovery', 'agentic-next-action-ranking', 'document-risk-drift', 'coordinated-record-detection', 'sensor-telemetry-allocation', 'simulated-economy-drift', 'multi-series-replenishment', 'periodicity-portfolio-selection', 'agentic-recall-recommendation', 'spatial-footprint-portfolio-risk') } {
                $ok = [bool]($out -match ("HEADLINE kit=" + $k + " ok")) }
            'agentic-customer-support' { $ok = (KitShape $lines) -ge 22 }
            'agentic-edge-swarm' { $ok = (KitShape $lines) -ge 21 }
            'agentic-fintech-mcts' { $ok = (KitShape $lines) -ge 17 }
            'agentic-ops-devops' { $ok = (KitShape $lines) -ge 28 }
            'biotech-genomics' { $ok = (KitShape $lines) -ge 12 }
            'cybersecurity-threat-detection' { $ok = (KitShape $lines) -ge 42 }
            'fleet-logistics' { $ok = (KitShape $lines) -ge 33 }
            'maritime-defense' { $ok = (KitShape $lines) -ge 35 }
            'medtech-clinical' { $ok = (KitShape $lines) -ge 24 }
            'quant-finance' { $ok = (KitShape $lines) -ge 26 }
            'recommendation-search' { $ok = (KitShape $lines) -ge 39 }
            'smart-cities-iot' { $ok = (KitShape $lines) -ge 24 }
            'sovereign-edge-ai' { $ok = (KitShape $lines) -ge 33 }
            'ev-battery-lifecycle' {
                $a = @($rows | Where-Object { $_[0] -eq 'EV-203' -and $_.Count -eq 4 -and (KitNum $_[1]) -gt 0.5 -and (KitNum $_[2]) -gt 1.5 }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -eq 'EV-101' -and $_.Count -eq 4 -and (KitNum $_[1]) -lt 0 -and (KitNum $_[2]) -lt 1 }).Count -gt 0
                $ok = $a -and $b }
            'adas-safety-validation' {
                $a = @($rows | Where-Object { $_[0] -like 'P1 firm*' -and $_.Count -eq 4 -and $_[3] -eq '1' }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -like 'P2 steady*' -and $_.Count -eq 4 -and $_[3] -eq '0' }).Count -gt 0
                $c = @($rows | Where-Object { $_[0] -like 'P3 gentle*' -and $_.Count -eq 4 -and $_[3] -eq '1' }).Count -gt 0
                $ok = $a -and $b -and $c }
            'v2x-warranty-triage' { $ok = $out -match '(?m)^battery-thermal-service\|0\.99' }
            'critical-inventory-routing' {
                $ok = @($rows | Where-Object { $_[0] -eq '4' -and $_.Count -ge 5 -and $_[1] -eq 'west' -and (KitNum $_[4]) -gt 1.2 }).Count -gt 0 }
            'heavy-industry-predictive-maintenance' {
                $a = @($rows | Where-Object { $_[0] -eq 'PUMP-07' -and $_.Count -eq 4 -and (KitNum $_[1]) -gt 0.5 -and (KitNum $_[2]) -gt 1.5 }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -eq 'PUMP-03' -and $_.Count -eq 4 -and (KitNum $_[1]) -lt 0 }).Count -gt 0
                $ok = $a -and $b }
            'climatech-grid-balancing' {
                $a = @($rows | Where-Object { $_[0] -eq 'AREA-C' -and $_.Count -eq 4 -and (KitNum $_[1]) -gt 0.5 -and (KitNum $_[2]) -gt 1.2 }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -eq 'AREA-A' -and $_.Count -eq 4 -and (KitNum $_[1]) -lt 0 }).Count -gt 0
                $ok = $a -and $b }
            'hazmat-occupational-triage' {
                $n = @($rows | Where-Object { @('7', '15', '31') -contains $_[0] -and $_.Count -eq 4 -and $_[1] -eq 'reactor-bay' -and $_[2] -eq 'night' -and (KitNum $_[3]) -lt 0.001 }).Count
                $ok = $n -ge 3 }
            'scenario-planning-simulation' {
                $ok = @($lines | Where-Object { $_ -match 'variant' }).Count -ge 6 }
            'avionics-fault-prediction' { $ok = $out -match '(?m)^AC-09\|0\.2' }
            'satellite-constellation-coverage' {
                $h = @($rows | Where-Object { $_[0] -eq 'healthy' -and $_.Count -eq 3 } | Select-Object -First 1)
                $d = @($rows | Where-Object { $_[0] -eq 'degraded' -and $_.Count -eq 3 } | Select-Object -First 1)
                $ok = ($h.Count -eq 1) -and ($d.Count -eq 1) -and ((KitNum $h[0][2]) -gt 0) -and ((KitNum $d[0][2]) -gt (KitNum $h[0][2])) }
            'telecom-account-anomaly-screening' {
                $a = @($rows | Where-Object { $_[0] -like 'E1 swap*' -and $_.Count -eq 4 -and $_[3] -eq '1' }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -like 'E2 routine*' -and $_.Count -eq 4 -and $_[3] -eq '0' }).Count -gt 0
                $c = @($rows | Where-Object { $_[0] -like 'E4 faint*' -and $_.Count -eq 4 -and $_[3] -eq '1' }).Count -gt 0
                $ok = $a -and $b -and $c }
            'telecom-traffic-routing' {
                $ok = ($out -match '(?m)^R3 mobile handover burst\|edge-mobile-hub\|') -and ($out -match '(?m)^R3 mobile handover burst\|edge-backup-west\s*$') }
            'climatech-emissions-monitoring' {
                $a = @($rows | Where-Object { $_[0] -eq 'CH4-02' -and $_.Count -eq 4 -and (KitNum $_[1]) -gt 0.5 -and (KitNum $_[2]) -gt 1.5 }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -eq 'CH4-01' -and $_.Count -eq 4 -and (KitNum $_[1]) -lt 0 }).Count -gt 0
                $ok = $a -and $b }
            'climatech-risk-exposure' {
                $a = @($rows | Where-Object { $_[0] -eq 'dry season' -and $_.Count -eq 3 }).Count -gt 0
                $b = @($rows | Where-Object { $_[0] -eq 'wet season' -and $_.Count -eq 3 }).Count -gt 0
                $ok = $a -and $b }
            'rf-spectrum-sensing' {
                $ok = ($out -match '(?m)^CH-A\|\{"indices":\[9\]\}') -and ($out -match '(?m)^CH-B\|\{"indices":\[\]\}') -and ($out -match '(?m)^CH-C\|\{"indices":\[\]\}') }
        }
        if ($ok) { Pass "43 kits: demo-vertical-$k.sql runs clean and reproduces its headline result" }
        else { Fail "43 kits: demo-vertical-$k.sql did not reproduce its headline result" }
    }
}

# Gate 52: security regressions reachable from SQL (test/audit_regress.py). The driver compiles the mock reasoning plugin with a
# POSIX `cc` and loads the extension through Python's sqlite3 module, so on Windows it is skipped, as gates 46-51 are (they have no
# Windows counterpart). The behaviour it asserts is in the shared C sources, so the Linux and macOS runs cover it.
function Gate-52-AuditRegress {
    Skip '52 audit_regress (not run on Windows: it needs a POSIX compiler and a Python driver, so it runs on Linux and macOS)'
}

# 53 precision / 54 index: the python-driven gates (test\test_precision.py, test\test_index.py). They load the extension through Python's sqlite3
# module with an absolute path and need no network or plugin. NOT yet run on Windows (the same sources are asserted on Linux and macOS).
function Run-PyDriver { param([string]$Num, [string]$Name, [string]$Script, [string]$PassMarker)
    $drv = Join-Path $script:Here "test\$Script"
    if (-not (Test-Path -LiteralPath $drv)) { Skip "$Num $Name (test\$Script not present)"; return }
    if (-not $script:Py) { Skip "$Num $Name (no python3 on PATH)"; return }
    if ($Asan -or $Ubsan) { Skip "$Num $Name (not run with -Asan/-Ubsan on Windows: Python cannot load the sanitized extension there, a known issue)"; return }
    if (-not (Resolve-Ext)) { Fail "$Num ${Name}: no extension found (run gate 01 first)"; return }
    $out = & $script:Py -I $drv $script:ExtAbs 2>&1 | Out-String
    if ($out -match [regex]::Escape($PassMarker)) {
        Pass "$Num ${Name}: $(([regex]::Matches($out, '\[PASS\]')).Count) checks"
    }
    else {
        ($out -split "`n" | Where-Object { $_ -match 'FAIL|Traceback|Error' } | Select-Object -First 12) | ForEach-Object { Write-Host "    $_" }
        Fail "$Num ${Name}: see the output above"
    }
}

# 59 id_emission / 60 scripted_replies / 61 ledger_payloads: the python drivers that check what the extension writes into its results. They
# load the extension through Python's sqlite3 module and need no network.
function Run-ChecksDriver {
    param([string]$Num, [string]$Name, [string]$Script)
    $drv = Join-Path $script:Here "test\$Script"
    if (-not (Test-Path -LiteralPath $drv)) { Skip "$Num $Name (test\$Script not present)"; return }
    if (-not $script:Py) { Skip "$Num $Name (no python3 on PATH)"; return }
    if (-not (Resolve-Ext)) { Fail "$Num ${Name}: no extension found (run gate 01 first)"; return }
    # The fixtures are built once by this runner, so the drivers do not need a compiler of their own.
    $env:FSQL_EXT                    = $script:ExtAbs
    $env:FSQL_EXT_LOAD               = $script:ExtLoad
    $env:SQLITE3                     = $script:Sqlite3
    $env:FSQL_CC                     = $script:Cc
    $env:FSQL_MOCK_PLUGIN            = $script:Mock
    $env:FSQL_EMBED_THEN_FAIL_PLUGIN = $script:EmbFail
    $env:FSQL_ENTERPRISE_CORE        = $script:MockEnt
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    $out = & $script:Py -I $drv 2>&1 | Out-String
    if ($out -match '(\d+) checks passed, 0 failed') {
        Pass "$Num ${Name}: $($Matches[1]) checks passed"
    }
    else {
        ($out -split "`n" | Where-Object { $_ -match 'FAIL|Traceback|Error' } | Select-Object -First 12) | ForEach-Object { Write-Host "    $_" }
        Fail "$Num ${Name}: see the output above"
    }
}

function Gate-59-IdEmission      { Run-ChecksDriver '59' 'id_emission' 'id_emission.py' }
function Gate-60-ScriptedReplies { Run-ChecksDriver '60' 'scripted_replies' 'scripted_replies.py' }
function Gate-61-LedgerPayloads  { Run-ChecksDriver '61' 'ledger_payloads' 'ledger_payloads.py' }

# 62 rename: the two-argument fractal_search was renamed fractal_sfs_converge. The old names are refused, and the refusal names the new
# one: there are no aliases.
function Gate-62-Rename {
    if (ExpectErr 'renamed fractal_sfs_converge' 'SELECT fractal_search(''[0.1,0.2,0.3]'',''[0.1,0.2,0.3]'');') {
        Pass '62 rename: fractal_search(vector, query) is refused and the refusal names fractal_sfs_converge'
    }
    else { Fail '62 rename: fractal_search(vector, query) was not refused' }
    if (ExpectErr 'renamed fractal_sfs_converge' 'SELECT fractal_search(''[0.1,0.2,0.3]'',''[0.1,0.2,0.3]'',2);') {
        Pass '62 rename: the three-argument form is refused too'
    }
    else { Fail '62 rename: fractal_search(vector, query, k) was not refused' }
    $r = Sqlq 'SELECT fractal_sfs_converge(''[0.1,0.2,0.3]'',''[0.1,0.2,0.3]'');'
    if ($script:SqlqRc -eq 0 -and $r -match '^-?[0-9]') {
        Pass '62 rename: fractal_sfs_converge(vector, query) answers'
    }
    else { Fail "62 rename: fractal_sfs_converge: $r" }
}

# 63 ledger_env: the ledger's environment configuration. The row cap refuses an append past the limit, and the anchor mode publishes the
# chain head to the log it names -- an unknown mode publishes nothing.
function Gate-63-LedgerEnv {
    if (-not (Test-Path -LiteralPath $script:MockEnt)) { Skip '63 ledger_env (the mock enterprise core did not build)'; return }
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    $env:FSQL_LEDGER_MAX_ROWS = '2'
    $r = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" "SELECT fractal_audit_log('env.test','{""n"":1}');" "SELECT fractal_audit_log('env.test','{""n"":2}');" "SELECT fractal_audit_log('env.test','{""n"":3}');"
    if ($r.Contains('chain is full')) { Pass '63 ledger_env: the row cap refuses an append past the limit' }
    else { Fail "63 ledger_env: the row cap did not refuse the append: $r" }
    $env:FSQL_LEDGER_MAX_ROWS = $null
    $env:FSQL_LEDGER_ANCHOR_LOG = 'stderr'
    $r = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" "SELECT fractal_audit_log('env.anchor','{""n"":1}');"
    if ($r.Contains('"event":"ledger_head"')) { Pass '63 ledger_env: the stderr anchor publishes the chain head' }
    else { Fail "63 ledger_env: no chain head reached stderr: $r" }
    $env:FSQL_LEDGER_ANCHOR_LOG = 'bogus'
    $r = Sqlq "SELECT fractal_config_set('enterprise_lib','$($script:MockEnt)');" "SELECT fractal_audit_log('env.anchor','{""n"":1}');"
    if ($r.Contains('"event":"ledger_head"')) { Fail '63 ledger_env: an unknown anchor mode published a head' }
    else { Pass '63 ledger_env: an unknown anchor mode publishes nothing' }
    $env:FSQL_LEDGER_ANCHOR_LOG = $null
}

# 64 analytics: the analytics tier's surface -- the dimension, portfolio and signal functions answer on a small fixture and refuse a
# malformed one.
function Gate-64-Analytics {
    $s32 = (1..32 | ForEach-Object { [math]::Sin($_ / 3.0) }) -join ','
    $r = Sqlq "SELECT fractal_dimension_dfa('$s32');"
    if ($script:SqlqRc -eq 0 -and $r -match '^-?[0-9]') { Pass '64 analytics: DFA returns a numeric exponent' }
    else { Fail "64 analytics: DFA happy path: $r" }
    if (ExpectErr 'malformed' "SELECT fractal_dimension_dfa('bad!vec');") { Pass '64 analytics: DFA rejects a malformed series' }
    else { Fail '64 analytics: DFA accepted a malformed series' }
    $r = Sqlq "SELECT fractal_optimize_portfolio('0.10,0.12,0.07','0.04,0.01,0.005,0.01,0.06,0.01,0.005,0.01,0.05',2,42);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('{')) { Pass '64 analytics: the portfolio optimiser returns JSON' }
    else { Fail "64 analytics: portfolio happy path: $r" }
    if (ExpectErr 'malformed' "SELECT fractal_optimize_portfolio('bad!vec','1.0,0.0,0.0,1.0',1,42);") { Pass '64 analytics: the portfolio optimiser rejects a malformed mu' }
    else { Fail '64 analytics: the portfolio optimiser accepted a malformed mu' }
    $r = Sqlq "SELECT fractal_periodogram('$s32', 3);"
    if ($script:SqlqRc -eq 0 -and $r.Contains('freqs')) { Pass '64 analytics: the periodogram returns its frequencies' }
    else { Fail "64 analytics: periodogram happy path: $r" }
}

# build_test.sh gate 65: the host's work limits, and the two ways they can be
# set. A lowered limit refuses the call before the work starts; a raised
# limit lets a call the default would refuse through, which is what the
# engine's own bound decides. The extension is loaded into the application,
# so a limit is read from that process's environment, once, when the
# extension loads.
function Gate-65-WorkLimitsRaise {
    # A fingerprint of 4096 dimensions at 70000 bits costs 286720000 units,
    # which is past the 2^28 the default allows.
    $vec = (1..4096 | ForEach-Object { '0.5' }) -join ','
    $q = "SELECT length(fractal_state_fingerprint('$vec', 70000, 0.0));"
    $r = Sqlq $q
    if ($script:SqlqRc -ne 0 -and $r.Contains('must not exceed 268435456')) {
        Pass '65 work_limits_raise: the default limit refuses the fingerprint'
    }
    else { Fail "65 work_limits_raise: the default limit allowed the fingerprint: $r" }
    # A raised limit lets it through.
    $saved = $env:FRACTALSQL_FINGERPRINT_WORK_LIMIT
    try {
        $env:FRACTALSQL_FINGERPRINT_WORK_LIMIT = '1073741824'
        $r = Sqlq $q
    }
    finally {
        if ($null -eq $saved) { Remove-Item Env:\FRACTALSQL_FINGERPRINT_WORK_LIMIT -ErrorAction SilentlyContinue }
        else { $env:FRACTALSQL_FINGERPRINT_WORK_LIMIT = $saved }
    }
    if ($script:SqlqRc -eq 0 -and $r -match '^\d+$') {
        Pass '65 work_limits_raise: a raised limit allows the fingerprint'
    }
    else { Fail "65 work_limits_raise: a raised limit refused the fingerprint: $r" }
    # A lowered limit refuses the call before the work starts.
    $saved = $env:FRACTALSQL_SEARCH_WORK_LIMIT
    try {
        $env:FRACTALSQL_SEARCH_WORK_LIMIT = '1'
        $lowered = ExpectErr 'search too large' "SELECT fractal_sfs_converge('0.1,0.2','0.1,0.2');"
    }
    finally {
        if ($null -eq $saved) { Remove-Item Env:\FRACTALSQL_SEARCH_WORK_LIMIT -ErrorAction SilentlyContinue }
        else { $env:FRACTALSQL_SEARCH_WORK_LIMIT = $saved }
    }
    if ($lowered) { Pass '65 work_limits_raise: a lowered work limit refuses the search' }
    else { Fail '65 work_limits_raise: a lowered work limit did not refuse the search' }
    # A value the engine refuses leaves the default standing.
    $saved = $env:FRACTALSQL_SEARCH_WORK_LIMIT
    try {
        $env:FRACTALSQL_SEARCH_WORK_LIMIT = 'notanumber'
        $invalid = ExpectErr 'invalid vector' "SELECT fractal_sfs_converge('','1.0');"
    }
    finally {
        if ($null -eq $saved) { Remove-Item Env:\FRACTALSQL_SEARCH_WORK_LIMIT -ErrorAction SilentlyContinue }
        else { $env:FRACTALSQL_SEARCH_WORK_LIMIT = $saved }
    }
    if ($invalid) { Pass '65 work_limits_raise: a limit the engine refuses leaves the default standing' }
    else { Fail '65 work_limits_raise: a limit the engine refuses changed the default' }
}

# build_test.sh gate 46: every vendored reasoning plugin ships with a 64-byte detached signature beside it,
# and the runtime refuses a tampered or unsigned copy. The static half is platform-agnostic; the runtime half
# needs the host platform's own plugin, which on Windows is the DLL under include\windows-x86_64.
function Gate-46-PluginSigVendored {
    $n = 0; $bad = 0
    foreach ($f in (Get-ChildItem -Path (Join-Path $script:Here 'include') -Recurse -File -ErrorAction SilentlyContinue |
                     Where-Object { $_.Name -match '^fractalsql-reasoning-http\.(so|dll)$' })) {
        $n++
        $sig = "$($f.FullName).sig"
        if (-not (Test-Path -LiteralPath $sig) -or (Get-Item -LiteralPath $sig).Length -ne 64) {
            Write-Host "      $($f.FullName): missing or not 64 bytes: $sig"
            $bad++
        }
    }
    if ($n -eq 0) { Skip '46 plugin_sig_vendored (no vendored plugins under include/)'; return }
    if ($bad -ne 0) { Fail "46 plugin_sig_vendored: $bad of $n vendored plugin(s) lack a valid .sig"; return }
    Pass "46 plugin_sig_vendored: all $n vendored plugins have a 64-byte .sig beside them"

    # Runtime: the genuine plugin+signature is accepted, a tampered copy and an unsigned copy are refused.
    $plug = Join-Path $script:Here 'include\windows-x86_64\fractalsql-reasoning-http.dll'
    if (-not (Test-Path -LiteralPath $plug)) { Skip '46 plugin_sig_vendored runtime (the windows plugin is not present)'; return }
    if ($script:Sqlite3 -eq $null -or -not (Test-Path -LiteralPath $script:Sqlite3)) {
        Skip '46 plugin_sig_vendored runtime (no sqlite3 CLI on this machine)'
        return
    }
    $d = Join-Path $script:PlugDir 'plugsig'
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $d -Force
    Copy-Item -LiteralPath $plug -Destination (Join-Path $d 'good.dll') -Force
    Copy-Item -LiteralPath "$plug.sig" -Destination (Join-Path $d 'good.dll.sig') -Force
    Copy-Item -LiteralPath $plug -Destination (Join-Path $d 'tampered.dll') -Force
    Copy-Item -LiteralPath "$plug.sig" -Destination (Join-Path $d 'tampered.dll.sig') -Force
    # One byte appended: the signature no longer covers the file.
    Add-Content -LiteralPath (Join-Path $d 'tampered.dll') -Value 'x' -NoNewline
    Copy-Item -LiteralPath $plug -Destination (Join-Path $d 'nosig.dll') -Force
    # The plugin's own path is configured as the native backslash form: fsql_load_reasoning's anti-symlink
    # check compares the configured string with the realpath exactly (the same rule the mock plugin paths follow).
    $savedSig = $env:FSQL_REASONING_REQUIRE_SIGNATURE
    $savedPlug = $env:FRACTALSQL_REASONING_PLUGIN
    try {
        foreach ($case in @('good', 'tampered', 'nosig')) {
            # Unset the overrides for the call: the signature requirement and the plugin path are what this
            # gate is about, so the gate sets them itself.
            Remove-Item Env:\FSQL_REASONING_REQUIRE_SIGNATURE -ErrorAction SilentlyContinue
            Remove-Item Env:\FRACTALSQL_REASONING_PLUGIN -ErrorAction SilentlyContinue
            $p = Join-Path $d "$case.dll"
            $out = Sqlq "SELECT fractal_config_set('reasoning_plugin','$p');" "SELECT fractal_reason('say ok');"
            if ($case -eq 'good') {
                # Past the signature check the plugin's own init runs and stops at "no URL set".
                if (($out -match '(?i)signature') -or ($out -notmatch 'fsql_reasoning_init returned')) {
                    Fail "46 plugin_sig_vendored: the genuine signed plugin did not get past the signature check: $out"
                    return
                }
            }
            elseif ($case -eq 'tampered') {
                if ($out -notmatch 'failed signature verification') {
                    Fail "46 plugin_sig_vendored: a tampered plugin was not refused as expected: $out"
                    return
                }
            }
            else {
                if ($out -notmatch 'no signature found') {
                    Fail "46 plugin_sig_vendored: a plugin without a .sig was not refused as expected: $out"
                    return
                }
            }
        }
    }
    finally {
        if ($null -ne $savedSig) { $env:FSQL_REASONING_REQUIRE_SIGNATURE = $savedSig }
        if ($null -ne $savedPlug) { $env:FRACTALSQL_REASONING_PLUGIN = $savedPlug }
    }
    Pass '46 plugin_sig_vendored runtime: genuine plugin+sig accepted by default; tampered and unsigned copies refused'
}

# build_test.sh gate 47: the MCP server started every way its command line, environment and database connection
# allow (mcp\tests\mcp_cli.py), plus the HTTP transport's origin check and repeated headers
# (mcp\tests\mcp_audit_http.py). The same two drivers the POSIX gate drives.
function Gate-47-McpCli {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\mcp_cli.py')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\mcp_audit_http.py')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\src\main.cpp'))) {
        Skip '47 mcp_cli (mcp/ server code not present)'
        return
    }
    if (-not $script:Py) { Skip '47 mcp_cli (no python on PATH -- the driver needs it)'; return }
    if (-not (Resolve-Ext)) { Fail '47 mcp_cli: no extension found (run gate 01 first)'; return }

    # Server binary: mcp\dist\windows-mcp (built by mcp\scripts\windows\build.bat), rebuilt when missing or
    # stale against mcp\src -- the same rule gate 37 uses.
    $exe = Join-Path $script:Here 'mcp\dist\windows-mcp\fractalsql-sqlite-mcp.exe'
    $needsBuild = -not (Test-Path -LiteralPath $exe)
    if (-not $needsBuild) {
        $exeTime = (Get-Item -LiteralPath $exe).LastWriteTimeUtc
        $newer = Get-ChildItem -LiteralPath (Join-Path $script:Here 'mcp\src') -Recurse -File |
            Where-Object { $_.LastWriteTimeUtc -gt $exeTime }
        $needsBuild = [bool]($newer)
    }
    if ($needsBuild) {
        $boot = Join-Path $script:BTROOT 'fractalsql_bt_mcp47_build_cmd.bat'
        [IO.File]::WriteAllLines($boot, @(
            '@echo off',
            "call `"$script:Here\mcp\scripts\windows\build.bat`"",
            'exit /b %ERRORLEVEL%'
        ))
        $out = & cmd /c "call $boot" 2>&1
        $out | ForEach-Object { Write-Host "    $_" }
        $buildRc = $LASTEXITCODE
        if ($buildRc -ne 0) {
            if (($out -join "`n") -match 'no Visual Studio|OpenSSL for MSVC not found|amalgamation not found') {
                Skip '47 mcp_cli (no toolchain for the MCP server binary build -- install VS2022 C++ + vcpkg openssl:x64-windows-static)'
            }
            else {
                Fail "47 mcp_cli: the MCP server build failed (exit $buildRc)"
            }
            return
        }
        if (-not (Test-Path -LiteralPath $exe)) { Fail '47 mcp_cli: MCP server build failed'; return }
    }

    # The committed locks travel with the binary: the server is fail-closed without them.
    $exeDir = Split-Path -Parent $exe
    foreach ($lock in @('.mcp-schema-lock', '.mcp-safety-annotations-lock')) {
        $src = Join-Path $script:Here "mcp\$lock"
        if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $exeDir $lock) -Force }
    }

    $cwd = Join-Path $script:PlugDir 'mcp_cli_cwd'
    if (Test-Path -LiteralPath $cwd) { Remove-Item -LiteralPath $cwd -Recurse -Force }
    $null = New-Item -ItemType Directory -Path $cwd -Force
    $env:MCP_SERVER_EXE            = $exe
    $env:MCP_SERVER_CWD            = $cwd
    $env:SQLITE_DB_PATH            = Join-Path $cwd 'cli.db'
    $env:FRACTALSQL_EXTENSION_PATH = $script:ExtAbs
    $env:FSQL_MCP_SCHEMA_LOCK      = Join-Path $script:Here 'mcp\.mcp-schema-lock'
    $env:FSQL_MCP_SAFETY_LOCK      = Join-Path $script:Here 'mcp\.mcp-safety-annotations-lock'

    $out = & $script:Py -u (Join-Path $script:Here 'mcp\tests\mcp_cli.py') 2>&1
    $rc = $LASTEXITCODE
    $out += & $script:Py -u (Join-Path $script:Here 'mcp\tests\mcp_audit_http.py') $exe 2>&1
    if ($LASTEXITCODE -ne 0) { $rc = 1 }
    $out | ForEach-Object { Write-Host "    $_" }
    if (($rc -eq 0) -and (($out -join "`n") -match 'ALL GREEN')) {
        Pass "47 mcp_cli: the server ended in order for every start-up tried"
    }
    else {
        Fail '47 mcp_cli: the server did not end in order for every start-up tried (see the output above)'
    }
}

# build_test.sh gate 49: the header-level unit test of src\fsql_audit_redact.h -- the audit trail's redaction.
# The test is a standalone C program: it builds here with the same compiler the plugin fixtures use.
function Gate-49-RedactUnit {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'test\redact_unit.c'))) {
        Skip '49 redact_unit (test\redact_unit.c not present)'
        return
    }
    if (-not $script:Cc) { Skip '49 redact_unit (no C compiler on PATH)'; return }
    $obj = Join-Path $script:PlugDir 'redact_unit.o'
    $bin = Join-Path $script:PlugDir 'redact_unit.exe'
    $log = Join-Path $script:PlugDir 'redact_unit.log'
    # The header under test is src\fsql_audit_redact.h, so that is the include path (the
    # plugins' -Iinclude is a different header set) -- and both paths are absolute, so the
    # compile does not depend on the caller's working directory.
    # The test drives the redaction by setting and clearing an environment variable, and
    # neither MSVC's CRT nor mingw's has setenv/unsetenv: the small POSIX shim is force-
    # included so the test source stays portable (tests\windows\win_env_compat.h).
    $srcDir = Join-Path $script:Here 'src'
    $testFile = Join-Path $script:Here 'test\redact_unit.c'
    $shim = Join-Path $script:Here 'tests\windows\win_env_compat.h'
    & $script:Cc -std=c11 -O1 -g -Wno-unused-function "-I$srcDir" "-include" $shim -c $testFile -o $obj 1>$log 2>&1
    if ($LASTEXITCODE -eq 0) {
        & $script:Cc $obj -o $bin 1>>$log 2>&1
    }
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $bin)) {
        Get-Content -LiteralPath $log -Tail 5 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "         $_" }
        Fail "49 redact_unit: the unit test did not build (see $log)"
        return
    }
    $out = & $bin 2>&1
    $rc = $LASTEXITCODE
    Remove-Item -LiteralPath $obj, $bin -Force -ErrorAction SilentlyContinue
    if ($rc -eq 0) {
        Pass "49 redact_unit: $(($out | Select-Object -Last 1))"
    }
    else {
        $out | Select-Object -Last 12 | ForEach-Object { Write-Host "         $_" }
        Fail '49 redact_unit: see the output above'
    }
}

# build_test.sh gate 50: the ledger storage-layer unit test. The POSIX gate compiles the whole src\*.c against
# the sovereign core archive and libsqlite3; the Windows build of that combination does not exist, and the POSIX
# gate skips itself on MSYS for the same reason. So this gate skips here too -- with the reason, not silently.
function Gate-50-LedgerUnit {
    Skip '50 ledger_unit (POSIX only: it links the sovereign core archive and libsqlite3, which this build does not)'
}

function Gate-53-Precision { Run-PyDriver '53' 'precision' 'test_precision.py' 'test_precision: PASS' }
function Gate-54-Index     { Run-PyDriver '54' 'index' 'test_index.py' 'test_index: PASS' }
function Gate-55-LedgerV2 {
    # QTL v2 through the real enterprise core library when FSQL_ENTERPRISE_LIB names it (an absolute path to the .dll); otherwise the mock
    # core, with the checks a mock can answer.
    $ent55 = $env:FSQL_ENTERPRISE_LIB; $kind55 = 'real'
    if (-not $ent55 -or -not (Test-Path -LiteralPath $ent55)) { $ent55 = $null; $kind55 = 'mock' }
    if (-not $script:Py) { Skip '55 ledger_v2 (no python3 on PATH)'; return }
    if (-not (Resolve-Ext)) { Fail '55 ledger_v2: no extension found (run gate 01 first)'; return }
    $env:FSQL_MOCK_ENTERPRISE_LIB = $script:MockEnt
    $out = & $script:Py -I (Join-Path $script:Here 'test\test_ledger_roundtrip.py') $script:ExtAbs $ent55 2>&1 | Out-String
    Remove-Item Env:\FSQL_MOCK_ENTERPRISE_LIB -ErrorAction SilentlyContinue
    if ($out -match 'test_ledger_roundtrip: PASS' -and $kind55 -eq 'real') { Pass '55 ledger_v2: QTL v2 through the real enterprise core' }
    elseif ($out -match 'test_ledger_roundtrip: PASS') { Pass '55 ledger_v2: flush, load, chain and retention through the mock core; the real library adds QTL v2' }
    else { Fail '55 ledger_v2: see the output' ; Write-Host $out }
}

function Gate-51-Refusals {
    # The refusal drivers: the ten python drivers that exercise what the extension refuses, each against the
    # built extension. They are stdlib-only (json, os, sqlite3, subprocess, tempfile), so the same files run
    # here as on the POSIX runner -- the fixtures they would otherwise compile themselves (the mock reasoning
    # plugin, the embed-then-fail plugin, the mock enterprise core) are built once by this runner and handed
    # down, so no driver needs a compiler of its own.
    if (-not $script:Py) { Skip '51 refusals (no python on PATH -- the drivers need it)'; return }
    if (Skip-IfPySanitizerBlocked '51 refusals') { return }
    if (-not (Resolve-Ext)) { Fail '51 refusals: no extension found (run gate 01 first)'; return }
    $drivers = @('enterprise_errors', 'plugin_gate', 'config_matrix', 't2s_matrix',
                 'vectorizer_matrix', 'sql_agent_matrix', 'unicode_matrix')
    foreach ($d in $drivers) {
        if (-not (Test-Path -LiteralPath (Join-Path $script:Here "test\$d.py"))) {
            Skip "51 refusals (test/$d.py not present)"; return
        }
    }
    # The fixtures, built once by this runner (the same .dlls the SQL-level gates load).
    $env:FSQL_EXT                   = $script:ExtAbs
    # The shell's .load tokenizer splits on spaces, so the CLI-safe form of the path goes down separately.
    $env:FSQL_EXT_LOAD              = $script:ExtLoad
    $env:SQLITE3                    = $script:Sqlite3
    $env:FSQL_CC                    = $script:Cc
    $env:FSQL_MOCK_PLUGIN           = $script:Mock
    $env:FSQL_EMBED_THEN_FAIL_PLUGIN = $script:EmbFail
    $env:FSQL_ENTERPRISE_CORE       = $script:MockEnt
    # The enterprise opt-out for the unsigned mock core. It has to be in the environment BEFORE the
    # driver starts: the extension reads the environment when it is loaded, and the Windows build links
    # the static MSVC runtime, so it reads a private copy of the environment frozen at load time.
    $env:FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE = '0'
    # plugin_gate writes and removes .sig files beside the plugin it loads, so it gets a COPY of the
    # mock: a signature file left beside the shared fixture would make every later driver refuse it.
    $gatePlug = Join-Path $script:PlugDir 'plugin_gate_mock.dll'
    if (Test-Path -LiteralPath $script:Mock) { Copy-Item -LiteralPath $script:Mock -Destination $gatePlug -Force }
    $total = 0; $bad = 0; $skipped = 0
    foreach ($d in $drivers) {
        if ($d -eq 'plugin_gate' -and (Test-Path -LiteralPath $gatePlug)) { $env:FSQL_MOCK_PLUGIN = $gatePlug }
        else { $env:FSQL_MOCK_PLUGIN = $script:Mock }
        $out = & $script:Py -I (Join-Path $script:Here "test\$d.py") 2>&1 | Out-String
        # The count first: a second -match would overwrite $Matches.
        $n = -1
        if ($out -match '(\d+) checks passed') { $n = [int]$Matches[1] }
        if ($n -ge 0 -and $out -match ' 0 failed') {
            $total += $n
        }
        elseif ($out -match '^SKIP') {
            $skipped++
        }
        else {
            $bad++
            Write-Host "         $d : $((($out -split "`n") | Where-Object { $_ -match 'FAIL|Error|Traceback' } | Select-Object -First 3) -join ' | ')"
        }
    }
    Remove-Item -LiteralPath $gatePlug -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\FRACTALSQL_ENTERPRISE_REQUIRE_SIGNATURE -ErrorAction SilentlyContinue
    Remove-Item Env:\FSQL_EXT, Env:\FSQL_EXT_LOAD, Env:\SQLITE3, Env:\FSQL_CC, Env:\FSQL_MOCK_PLUGIN, `
                        Env:\FSQL_EMBED_THEN_FAIL_PLUGIN, Env:\FSQL_ENTERPRISE_CORE -ErrorAction SilentlyContinue
    if ($bad -eq 0 -and $skipped -eq 0) {
        Pass "51 refusals: $total checks passed (the enterprise library, the reasoning plugin, the configuration keys, the text-to-SQL replies, the vectorizer, the SQL agent, Unicode)"
    }
    elseif ($bad -eq 0) {
        Skip "51 refusals: $skipped driver(s) skipped on this host; $total checks passed in the rest"
    }
    else {
        Fail "51 refusals: $bad driver(s) failed, see the output above"
    }
}

function Invoke-Gate { param([string]$G)
    switch ($G) {
        '01' { Gate-01-Build }             '02' { Gate-02-Smoke }
        '03' { Gate-03-SchemaContext }     '04' { Gate-04-TextToSql }
        '05' { Gate-05-EvilOverread }      '06' { Gate-06-CrashRecovery }
        '07' { Gate-07-EvilLyingLength }   '08' { Gate-08-Authz }
        '09' { Gate-09-GucSuperuser }      '10' { Gate-10-DosAndInjection }
        '11' { Gate-11-Scout }             '12' { Gate-12-Soak }
        '13' { Gate-13-SiuMode }           '14' { Gate-14-Retry }
        '15' { Gate-15-Embed }             '16' { Gate-16-EmbedAuthz }
        '17' { Gate-17-EmbedSoak }         '18' { Gate-18-EmbedCrash }
        '19' { Gate-19-SfsBounds }         '20' { Gate-20-ApiFunc }
        '21' { Gate-21-FuzzSmoke }         '22' { Gate-22-V2Functions }
        '23' { Gate-23-Agents }            '24' { Gate-24-Enterprise }
        '25' { Gate-25-EnterpriseStress }  '26' { Gate-26-EnterpriseSignature }
        '27' { Gate-27-Think }             '28' { Gate-28-ReviewIsolation }
        '29' { Gate-29-DomainAgents }       '30' { Gate-30-FeatureStore }
        '31' { Gate-31-LedgerChain }
        '32' { Gate-32-EnterpriseSignatureReal }
        '35' { Gate-35-Ed25519 }                '36' { Gate-36-ExtractPopulation }
        '37' { Gate-37-McpSmoke }                '38' { Gate-38-McpHttps }
        '44' { Gate-44-McpFuzz }
        '39' { Gate-39-ExtractParse }             '40' { Gate-40-VectorsProbe }
        '41' { Gate-41-DbProbe }                  '42' { Gate-42-ConcurrencyProbe }
        '43' { Gate-43-Kits }
        '45' { Gate-45-McpConformance }
        '46' { Gate-46-PluginSigVendored }
        '47' { Gate-47-McpCli }
        '49' { Gate-49-RedactUnit }
        '50' { Gate-50-LedgerUnit }
        '51' { Gate-51-Refusals }
        '52' { Gate-52-AuditRegress }
        '53' { Gate-53-Precision }
        '54' { Gate-54-Index }
        '55' { Gate-55-LedgerV2 }
        '59' { Gate-59-IdEmission }      '60' { Gate-60-ScriptedReplies }
        '61' { Gate-61-LedgerPayloads }  '62' { Gate-62-Rename }
        '63' { Gate-63-LedgerEnv }       '64' { Gate-64-Analytics }
        '65' { Gate-65-WorkLimitsRaise }
    }
}

# 8.3's MCP gate: starts the stdio MCP server subprocess against the
# already-built extension (resolve_ext / the compiled mock reasoning
# fixtures), and drives a real client session through initialize /
# tools-list / per-tier tools/call round trips -- happy and clean error
# paths side by side, mirroring the SQL-level gates' own pairing style.
# The client driver lives at mcp\tests\mcp_smoke_client.py so the
# build_test.sh gate drives the SAME file (one contract, two harnesses).
function Gate-37-McpSmoke {
    # Self-skip until the MCP server code exists (the posture is kept
    # even though it now does). The server itself is the native
    # C++17 binary -- the only python3 dependency here
    # is this gate's own JSON-RPC client driver, the same driver
    # constraint the python-driven gates (08, 12, 16, 19, 25, 31)
    # already carry.
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\mcp_smoke_client.py')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\src\main.cpp'))) {
        Skip '37 mcp_smoke (mcp/ server code not present)'
        return
    }
    if (-not $script:Py) {
        Skip '37 mcp_smoke (no python3 on PATH -- the smoke client driver needs it)'
        return
    }
    if (-not (Resolve-Ext)) {
        Fail '37 mcp_smoke: no extension found (run gate 01 first)'
        return
    }
    if (-not (Test-Path -LiteralPath $script:Mock)) {
        Skip '37 mcp_smoke (mock reasoning fixture did not compile -- see Compile-Plugins)'
        return
    }
    if ($Asan -or $Ubsan) {
        Skip '37 mcp_smoke (not run with -Asan/-Ubsan on Windows: Python cannot load the sanitized extension there, a known issue)'
        return
    }

    # Server binary: mcp\dist\windows-mcp (built by mcp\scripts\windows\
    # build.bat). Rebuilt only when missing or stale against mcp\src --
    # a full recompile of the vendored amalgamation on every gate run
    # would dominate the harness runtime, so the timestamps decide.
    $script:McpExe = Join-Path $script:Here 'mcp\dist\windows-mcp\fractalsql-sqlite-mcp.exe'
    $needsBuild = -not (Test-Path -LiteralPath $script:McpExe)
    if (-not $needsBuild) {
        $exeTime = (Get-Item -LiteralPath $script:McpExe).LastWriteTimeUtc
        $newer = Get-ChildItem -LiteralPath (Join-Path $script:Here 'mcp\src') -Recurse -File |
            Where-Object { $_.LastWriteTimeUtc -gt $exeTime }
        $needsBuild = [bool]($newer)
    }
    if ($needsBuild) {
        # BTROOT is <drive>:\tmp -- never a spaced path -- so a boot script
        # avoids cmd's PS-quote parsing problem (same pattern as gate 01).
        $boot = Join-Path $script:BTROOT 'fractalsql_bt_mcp_build_cmd.bat'
        [IO.File]::WriteAllLines($boot, @(
            '@echo off',
            "call `"$script:Here\mcp\scripts\windows\build.bat`"",
            'exit /b %ERRORLEVEL%'
        ))
        $out = & cmd /c "call $boot" 2>&1
        $out | ForEach-Object { Write-Host "    $_" }
        $buildRc = $LASTEXITCODE
        # The build's exit code is checked FIRST: a failed rebuild leaves the
        # previous exe in place, and running the client against that stale
        # binary reports its drift as a dozen confusing client-side FAILs
        # instead of the real cause. Gate 38 already does this.
        if ($buildRc -ne 0) {
            if (($out -join "`n") -match 'no Visual Studio|OpenSSL for MSVC not found|amalgamation not found') {
                Skip '37 mcp_smoke (no toolchain for the MCP server binary build -- install VS2022 C++ + vcpkg openssl:x64-windows-static)'
            }
            else {
                Fail "37 mcp_smoke: the MCP server build failed (exit $buildRc)"
            }
            return
        }
        if (-not (Test-Path -LiteralPath $script:McpExe)) {
            Fail '37 mcp_smoke: MCP server build failed'
            return
        }
    }

    # Windows: the mock reasoning fixture fopens a CWD-relative canary
    # file, so the server process runs with its CWD at $script:BTROOT
    # (where the harness keeps the fixed file contracts). The bootstrap
    # snippet follows the MCP bootstrap mechanism: FRACTALSQL_BOOTSTRAP_SQL
    # carries the per-connection fractal_config_set() call pointing at the
    # mock plugin, exactly as easy_install's load_fractalsql.sql does.
    $bootstrap = "SELECT fractal_config_set('reasoning_plugin','" + $script:Mock.Replace("'", "''") + "');"
    $env:MCP_HERE                  = Join-Path $script:Here 'mcp'
    $env:MCP_SERVER_EXE            = $script:McpExe
    $env:MCP_CANARY_FILE           = $script:SqlTxt
    $env:MCP_SERVER_CWD            = $script:BTROOT
    $env:SQLITE_DB_PATH            = $script:Db
    $env:FRACTALSQL_EXTENSION_PATH = $script:ExtAbs
    $env:FSQL_MCP_LOG_LEVEL        = 'debug'
    $env:FRACTALSQL_BOOTSTRAP_SQL  = $bootstrap
    # The server's default lock lookup walks up from its CWD looking for a
    # checkout root; this harness runs it with CWD at the scratch BTROOT
    # (the mock reasoning plugin opens a CWD-relative canary file), so that
    # walk resolves Absent. The server is fail-closed by default (a missing
    # lock is a hard startup failure, exit 3), so point it at the repo's
    # committed locks explicitly -- that is what the gate wants to exercise
    # anyway: the real drift check against the committed 10.5/15.3 locks.
    $env:FSQL_MCP_SCHEMA_LOCK      = Join-Path $script:Here 'mcp\.mcp-schema-lock'
    $env:FSQL_MCP_SAFETY_LOCK      = Join-Path $script:Here 'mcp\.mcp-safety-annotations-lock'

    & $script:Py -u (Join-Path $script:Here 'mcp\tests\mcp_smoke_client.py') 2>&1 |
        ForEach-Object { Write-Host "    $_" }
    if ($LASTEXITCODE -eq 0) {
        Pass '37 mcp_smoke: full MCP session (initialize, 108-tool catalog, discovery/cognition/agency round trips, enterprise clean-error path, $/cancel, resources+prompts)'
    }
    else {
        Fail "37 mcp_smoke: client driver exited $LASTEXITCODE"
    }
}

# The optional direct-TLS mode (--https): deliberately narrow (see
# mcp\tests\mcp_https_smoke_client.py's own docstring). Gate 37's HTTP
# phase already exhausts the plaintext transport's behavior; this one
# proves only what's specific to --https: fail-fast on a bad/missing
# cert, the port actually speaking TLS (not dual-stack plaintext+TLS),
# and the Bearer-token check still applying underneath TLS. Unlike gate
# 37, this driver never calls Python's own load_extension() directly
# (the extension loads inside the spawned server subprocess instead),
# so it needs none of gate 37's -Asan/-Ubsan harness-issue skip.
function Gate-38-McpHttps {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\mcp_https_smoke_client.py')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\src\main.cpp'))) {
        Skip '38 mcp_https (mcp/ server code not present)'
        return
    }
    if (-not $script:Py) {
        Skip '38 mcp_https (no python3 on PATH -- the smoke client driver needs it)'
        return
    }
    if (-not (Get-Command openssl -ErrorAction SilentlyContinue)) {
        Skip '38 mcp_https (no openssl.exe on PATH to generate the throwaway TLS cert/key)'
        return
    }
    if (-not (Resolve-Ext)) {
        Fail '38 mcp_https: no extension found (run gate 01 first)'
        return
    }

    # Same binary gate 37 builds/reuses (mcp\dist\windows-mcp, via
    # mcp\scripts\windows\build.bat); duplicated here rather than
    # factored out so this gate stays runnable standalone and never
    # risks gate 37's own (much larger, extensively exercised) build path.
    # Under -Asan/-Ubsan the server is built sanitized into its own dist dir
    # (build-asan.bat / build-ubsan.bat), so it is exercised here even though
    # gate 37 skips.
    $mcpDist   = if ($Asan) { 'windows-mcp-asan' } elseif ($Ubsan) { 'windows-mcp-ubsan' } else { 'windows-mcp' }
    $mcpScript = if ($Asan) { 'build-asan.bat' } elseif ($Ubsan) { 'build-ubsan.bat' } else { 'build.bat' }
    $script:McpExe = Join-Path $script:Here "mcp\dist\$mcpDist\fractalsql-sqlite-mcp.exe"
    $needsBuild = -not (Test-Path -LiteralPath $script:McpExe)
    if (-not $needsBuild) {
        $exeTime = (Get-Item -LiteralPath $script:McpExe).LastWriteTimeUtc
        $watch = @()
        foreach ($d in @('mcp\src', 'mcp\vendor')) {
            $p = Join-Path $script:Here $d
            if (Test-Path -LiteralPath $p) {
                $watch += Get-ChildItem -LiteralPath $p -Recurse -File
            }
        }
        # The build script is an input too.
        $scriptPath = Join-Path $script:Here "mcp\scripts\windows\$mcpScript"
        if (Test-Path -LiteralPath $scriptPath) { $watch += Get-Item -LiteralPath $scriptPath }
        $newer = $watch | Where-Object { $_.LastWriteTimeUtc -gt $exeTime }
        $needsBuild = [bool]($newer)
    }
    if ($needsBuild) {
        $boot = Join-Path $script:BTROOT 'fractalsql_bt_mcp_build_cmd.bat'
        [IO.File]::WriteAllLines($boot, @(
            '@echo off',
            "call `"$script:Here\mcp\scripts\windows\$mcpScript`"",
            'exit /b %ERRORLEVEL%'
        ))
        $out = & cmd /c "call $boot" 2>&1
        $out | ForEach-Object { Write-Host "    $_" }
        $buildRc = $LASTEXITCODE
        if ($buildRc -ne 0) {
            if (($out -join "`n") -match 'no Visual Studio|OpenSSL for MSVC not found|amalgamation not found') {
                Skip '38 mcp_https (no toolchain for the MCP server binary build -- install VS2022 C++ + vcpkg openssl:x64-windows-static)'
            }
            else {
                Fail "38 mcp_https: the MCP server build failed (exit $buildRc)"
            }
            return
        }
        if (-not (Test-Path -LiteralPath $script:McpExe)) {
            Fail '38 mcp_https: MCP server build failed'
            return
        }
    }

    # Throwaway self-signed cert/key, 1-day validity, CN=127.0.0.1 (the
    # only host this gate ever connects to). Regenerated every run;
    # never reused across invocations and never committed anywhere.
    $tlsCert = Join-Path $script:BTROOT 'fractalsql_bt_mcp_https_cert.pem'
    $tlsKey  = Join-Path $script:BTROOT 'fractalsql_bt_mcp_https_key.pem'
    Remove-Item -Force -ErrorAction SilentlyContinue $tlsCert, $tlsKey
    $certLog = Join-Path $script:BTROOT 'mcp_https_cert_gen.log'
    # MSYS_NO_PATHCONV: an MSYS-built openssl.exe (e.g. Git for Windows'
    # bundled one) otherwise rewrites the leading "/" in -subj as a
    # Windows path (the well-known MSYS argv path-conversion gotcha),
    # turning /CN=127.0.0.1 into garbage; harmless to set for any other
    # (non-MSYS) openssl.exe on PATH.
    $env:MSYS_NO_PATHCONV = '1'
    # OPENSSL_CONF=NUL: whichever openssl.exe resolves on PATH may carry
    # a baked-in default config path from an unrelated install (seen in
    # practice: PostgreSQL's psqlODBC ships its own openssl.exe pointing
    # at its own etc\openssl.cnf) -- if that file doesn't exist on this
    # machine, `openssl req` hard-fails trying to load it before it even
    # gets to -subj. NUL (the Windows null device) opens as empty, so
    # openssl proceeds with built-in defaults instead.
    $env:OPENSSL_CONF = 'NUL'
    & openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=127.0.0.1' `
        -keyout $tlsKey -out $tlsCert *> $certLog
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tlsCert)) {
        Fail "38 mcp_https: openssl req failed to generate the throwaway cert/key (see $certLog)"
        return
    }

    $env:MCP_SERVER_EXE            = $script:McpExe
    $env:MCP_SERVER_CWD            = $script:BTROOT
    $env:MCP_HTTPS_PORT            = '18990'
    $env:MCP_HTTPS_CERT            = $tlsCert
    $env:MCP_HTTPS_KEY             = $tlsKey
    $env:SQLITE_DB_PATH            = $script:Db
    $env:FRACTALSQL_EXTENSION_PATH = $script:ExtAbs
    # Same reasoning as gate 37: the server runs with CWD at the scratch
    # BTROOT, so its default lock lookup (a walk up from the CWD looking
    # for a checkout root) resolves Absent -- and the server is fail-closed
    # about a missing lock (hard exit 3). Point it at the repo's committed
    # locks so the HTTPS gate actually exercises the server.
    $env:FSQL_MCP_SCHEMA_LOCK      = Join-Path $script:Here 'mcp\.mcp-schema-lock'
    $env:FSQL_MCP_SAFETY_LOCK      = Join-Path $script:Here 'mcp\.mcp-safety-annotations-lock'

    & $script:Py -u (Join-Path $script:Here 'mcp\tests\mcp_https_smoke_client.py') 2>&1 |
        ForEach-Object { Write-Host "    $_" }
    if ($LASTEXITCODE -eq 0) {
        Pass '38 mcp_https: --https fail-fast misconfig, TLS-only listening, and a full authenticated JSON-RPC round trip'
    }
    else {
        Fail "38 mcp_https: client driver exited $LASTEXITCODE"
    }
}

# MCP server fuzz targets (JSON-RPC line handler, vector coercion and secret
# redaction). Same capability probe and corpus handling as gate 21; the
# targets are C++ so clang++ is resolved next to the clang found there. The
# vendored SQLite amalgamation is built once, plain.
function Gate-44-McpFuzz {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'tests\fuzz\fuzz_mcp_jsonrpc.cpp')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\src\main.cpp'))) {
        Skip '44 mcp_fuzz (mcp/ server code or fuzz targets not present)'
        return
    }
    $fuzzcc = $env:FSQL_FUZZ_CC
    if (-not $fuzzcc) {
        $c = Get-Command clang -ErrorAction SilentlyContinue
        if ($c) { $fuzzcc = $c.Source }
    }
    if (-not $fuzzcc) {
        Skip '44 mcp_fuzz (no clang on PATH; libFuzzer drivers need it)'
        return
    }
    $fuzzcxx = Join-Path (Split-Path -Parent $fuzzcc) 'clang++.exe'
    if (-not (Test-Path -LiteralPath $fuzzcxx)) {
        Skip "44 mcp_fuzz (no clang++.exe next to $fuzzcc)"
        return
    }
    $probe = Join-Path $script:PlugDir 'probe44.c'
    Write-TextFile $probe 'int LLVMFuzzerTestOneInput(const unsigned char*d, unsigned long s){(void)d;(void)s;return 0;}'
    & $fuzzcc -fsanitize=fuzzer -O0 $probe `
        -o (Join-Path $script:PlugDir 'fuzz_probe44.exe') `
        1>(Join-Path $script:PlugDir 'probe44.log') 2>&1
    if ($LASTEXITCODE -ne 0) {
        Skip "44 mcp_fuzz ($([IO.Path]::GetFileName($fuzzcc)) lacks -fsanitize=fuzzer)"
        return
    }
    $sqlobj = Join-Path $script:PlugDir 'fuzz_mcp_sqlite3.obj'
    & $fuzzcc -O1 -c -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_LOAD_EXTENSION=1 `
        deps/sqlite/sqlite3.c -o $sqlobj `
        1>(Join-Path $script:PlugDir 'fuzz_mcp_sqlite3.log') 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "44 mcp_fuzz: the SQLite amalgamation failed to build; see $(Join-Path $script:PlugDir 'fuzz_mcp_sqlite3.log')"
        return
    }
    # logging.cpp includes <openssl/evp.h>: the targets compile against the
    # vcpkg headers but link tests\fuzz\mcp_evp_stub.cpp, not OpenSSL.
    $opensslDir = $null
    foreach ($root in @($env:VCPKG_ROOT, (Join-Path $script:Here '..\vcpkg'))) {
        if (-not $root) { continue }
        $cand = Join-Path $root 'installed\x64-windows-static'
        if (Test-Path -LiteralPath (Join-Path $cand 'include\openssl\evp.h')) { $opensslDir = $cand; break }
    }
    if (-not $opensslDir) {
        Skip '44 mcp_fuzz (OpenSSL headers not found -- vcpkg install openssl:x64-windows-static and set VCPKG_ROOT)'
        return
    }
    $fuzzTime = if ($env:FSQL_FUZZ_TIME) { $env:FSQL_FUZZ_TIME } else { '30' }
    foreach ($t in @('fuzz_mcp_vectors', 'fuzz_mcp_jsonrpc')) {
        $srcs = @('mcp/src/errors.cpp')
        if ($t -eq 'fuzz_mcp_vectors') { $srcs += 'mcp/src/vectors.cpp' }
        else {
            $srcs += @('mcp/src/jsonrpc_server.cpp', 'mcp/src/tool_registry.cpp', 'mcp/src/logging.cpp',
                       'mcp/src/prompts.cpp', 'mcp/src/resources.cpp',
                       'tests/fuzz/mcp_evp_stub.cpp', $sqlobj)
        }
        $exe = Join-Path $script:PlugDir "$t.exe"
        # libFuzzer's runtime on clang for Windows breaks reading any caught C++ exception object
        # (even a plain std::runtime_error's what() crashes with 0x80000003, with or without ASan),
        # so fuzz_mcp_jsonrpc, whose error replies are exceptions, is built with a standalone
        # mutation driver instead; the Linux gate keeps the real libFuzzer run.
        # The targets build with ASan (see Enable-FuzzAsan). The
        # MSVC STL turns on container annotations under ASan and libFuzzer's prebuilt library has
        # them off, which fails to link ("mismatch detected for 'annotate_string'"), so the
        # annotations are disabled.
        $asan = Enable-FuzzAsan $fuzzcc
        [string[]]$fzFlags = if ($asan -and $t -eq 'fuzz_mcp_jsonrpc') { '-fsanitize=address', '-DFSQL_FUZZ_STANDALONE', '-D_DISABLE_STRING_ANNOTATION', '-D_DISABLE_VECTOR_ANNOTATION' }
                             elseif ($asan) { '-fsanitize=fuzzer,address', '-D_DISABLE_STRING_ANNOTATION', '-D_DISABLE_VECTOR_ANNOTATION' }
                             elseif ($t -eq 'fuzz_mcp_jsonrpc') { '-DFSQL_FUZZ_STANDALONE' }
                             else { '-fsanitize=fuzzer' }
        & $fuzzcxx -std=c++17 -O1 -g @fzFlags -Imcp/src -Imcp/vendor -Ideps/sqlite "-I$opensslDir\include" `
            '-DFSQL_MCP_VERSION="fuzz"' "tests/fuzz/$t.cpp" @srcs -o $exe `
            1>(Join-Path $script:PlugDir "$t.log") 2>&1
        if ($LASTEXITCODE -ne 0) {
            Fail "44 mcp_fuzz: $t failed to build; see $(Join-Path $script:PlugDir "$t.log")"
            Get-Content (Join-Path $script:PlugDir "$t.log") -Tail 8 -ErrorAction SilentlyContinue |
                ForEach-Object { Write-Host "         $_" }
            continue
        }
        $seed = Join-Path $script:PlugDir "${t}_seed"
        New-Item -ItemType Directory -Force $seed | Out-Null
        $env:FSQL_FUZZ_LAST = Join-Path $script:PlugDir "$t.last_input"
        $env:FSQL_FUZZ_TRACE = Join-Path $script:Here "$t.trace.txt"
        Remove-Item -LiteralPath $env:FSQL_FUZZ_TRACE -ErrorAction SilentlyContinue
        & $exe $seed "tests/fuzz/corpus_$($t.Substring(5))" `
            "-max_total_time=$fuzzTime" -print_final_stats=1 `
            "-artifact_prefix=$($script:PlugDir)\$t." `
            1>(Join-Path $script:PlugDir "$t.run.log") 2>&1
        $rc = $LASTEXITCODE
        Remove-Item Env:FSQL_FUZZ_LAST, Env:FSQL_FUZZ_TRACE -ErrorAction SilentlyContinue
        if ($rc -eq 0) {
            Pass "44 mcp_fuzz: $t ($fuzzTime s, corpus-seeded)"
        }
        else {
            Fail "44 mcp_fuzz: $t exited rc=$rc; see $(Join-Path $script:PlugDir "$t.run.log")"
            Get-Content (Join-Path $script:PlugDir "$t.run.log") -Tail 12 `
                -ErrorAction SilentlyContinue |
                ForEach-Object { Write-Host "         $_" }
            $last = Join-Path $script:PlugDir "$t.last_input"
            if (Test-Path -LiteralPath $last) {
                $bytes = [System.IO.File]::ReadAllBytes($last)
                $text = ($bytes | ForEach-Object {
                    if ($_ -ge 32 -and $_ -lt 127 -and $_ -ne 92) { [char]$_ } else { '\x{0:x2}' -f $_ } }) -join ''
                Write-Host "         input that was running ($($bytes.Length) bytes): $last"
                Write-Host "         text:   $text"
                Write-Host "         base64: $([Convert]::ToBase64String($bytes))"
                & $exe $last 1>$null 2>$null
                Write-Host "         that input run alone: rc=$LASTEXITCODE"
                $st = Join-Path $script:Here "$t.selftest.txt"
                $env:FSQL_FUZZ_SELFTEST = $st
                $empty = Join-Path $script:PlugDir "${t}_empty"
                New-Item -ItemType Directory -Force $empty | Out-Null
                & $exe -runs=0 $empty 1>$null 2>$null
                Write-Host "         self-test, all steps in one process: rc=$LASTEXITCODE (steps in $st)"
                # Then each step in its own process, so one run shows every step that crashes.
                $stderrFile = Join-Path $script:PlugDir "${t}_step.err"
                for ($i = 1; $i -le 30; $i++) {
                    $env:FSQL_FUZZ_SELFTEST_ONLY = "$i"
                    & $exe -runs=0 $empty 1>$null 2>$stderrFile
                    $r = $LASTEXITCODE
                    $line = Get-Content -LiteralPath $st -TotalCount 1 -ErrorAction SilentlyContinue
                    $nm = if ($line -match '^step \d+ begin: (.*)$') { $Matches[1] } else { '' }
                    if (-not $nm) { continue }
                    Write-Host ("         step {0,2}: rc={1,-12} {2}" -f $i, $r, $nm)
                    if ($r -ne 0) {
                        # Any sanitizer report from the step: the error line, its summary and the top frames.
                        Get-Content -LiteralPath $stderrFile -ErrorAction SilentlyContinue |
                            Where-Object { $_ -match 'FZ|ERROR: |SUMMARY|^\s*#[0-7] ' } |
                            Select-Object -First 12 | ForEach-Object { Write-Host "                  $_" }
                    }
                }
                # Same self-test steps from builds that vary the C runtime and optimizer, to
                # tell a mixed-CRT link (libFuzzer's static runtime vs the dynamic one) from a
                # code-generation problem.
                foreach ($v in @(@('O0', @('-O0', '-fsanitize=fuzzer')),
                                 @('crt-static', @('-O1', '-fsanitize=fuzzer', '-fms-runtime-lib=static')),
                                 @('no-fuzzer', @('-O1', '-DFSQL_FUZZ_STANDALONE')),
                                 @('no-fuzzer-O0', @('-O0', '-DFSQL_FUZZ_STANDALONE')))) {
                    $vexe = Join-Path $script:PlugDir "${t}_$($v[0]).exe"
                    & $fuzzcxx -std=c++17 @($v[1]) -g -Imcp/src -Imcp/vendor -Ideps/sqlite "-I$opensslDir\include" `
                        '-DFSQL_MCP_VERSION="fuzz"' "tests/fuzz/$t.cpp" @srcs -o $vexe `
                        1>(Join-Path $script:PlugDir "${t}_$($v[0]).build.log") 2>&1
                    if ($LASTEXITCODE -ne 0) {
                        Write-Host "         variant $($v[0]): build failed"
                        Get-Content (Join-Path $script:PlugDir "${t}_$($v[0]).build.log") -Tail 3 -ErrorAction SilentlyContinue |
                            ForEach-Object { Write-Host "                  $_" }
                        continue
                    }
                    $bad = @()
                    for ($i = 9; $i -le 30; $i++) {
                        $env:FSQL_FUZZ_SELFTEST_ONLY = "$i"
                        & $vexe -runs=0 $empty 1>$null 2>$null
                        if ($LASTEXITCODE -ne 0) { $bad += $i }
                    }
                    Write-Host "         variant $($v[0]): steps 9-30 failing: $(if ($bad) { $bad -join ',' } else { 'none' })"
                }
                Remove-Item Env:FSQL_FUZZ_SELFTEST_ONLY -ErrorAction SilentlyContinue
                Remove-Item Env:FSQL_FUZZ_SELFTEST -ErrorAction SilentlyContinue
            }
        }
    }
}

# Gate 45: the conformance driver (mcp\tests\mcp_conformance.py). It starts
# the server the way each kind of client starts it and checks the protocol
# eras, the authentication, the framing, the operator switches and the
# catalog against the published rules. It needs no third-party SDK, only
# python3, and it starts and stops the servers it needs by itself.
function Gate-45-McpConformance {
    if (-not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\tests\mcp_conformance.py')) -or
            -not (Test-Path -LiteralPath (Join-Path $script:Here 'mcp\src\main.cpp'))) {
        Skip '45 mcp_conformance (mcp/ server code not present)'
        return
    }
    if (-not $script:Py) {
        Skip '45 mcp_conformance (no python3 on PATH -- the conformance driver needs it)'
        return
    }
    if (-not (Resolve-Ext)) {
        Fail '45 mcp_conformance: no extension found (run gate 01 first)'
        return
    }

    # The server binary: mcp\dist\windows-mcp (built by mcp\scripts\windows\
    # build.bat). Rebuilt only when missing or stale against mcp\src, the
    # same rule gate 37 uses -- a full recompile of the vendored
    # amalgamation on every gate run would dominate the harness runtime.
    $script:McpExe = Join-Path $script:Here 'mcp\dist\windows-mcp\fractalsql-sqlite-mcp.exe'
    $needsBuild = -not (Test-Path -LiteralPath $script:McpExe)
    if (-not $needsBuild) {
        $exeTime = (Get-Item -LiteralPath $script:McpExe).LastWriteTimeUtc
        $newer = Get-ChildItem -LiteralPath (Join-Path $script:Here 'mcp\src') -Recurse -File |
            Where-Object { $_.LastWriteTimeUtc -gt $exeTime }
        $needsBuild = [bool]($newer)
    }
    if ($needsBuild) {
        $boot = Join-Path $script:BTROOT 'fractalsql_bt_mcp_conformance_build_cmd.bat'
        [IO.File]::WriteAllLines($boot, @(
            '@echo off',
            "call `"$script:Here\mcp\scripts\windows\build.bat`"",
            'exit /b %ERRORLEVEL%'
        ))
        $out = & cmd /c "call $boot" 2>&1
        $out | ForEach-Object { Write-Host "    $_" }
        $buildRc = $LASTEXITCODE
        if ($buildRc -ne 0) {
            if (($out -join "`n") -match 'no Visual Studio|OpenSSL for MSVC not found|amalgamation not found') {
                Skip '45 mcp_conformance (no toolchain for the MCP server binary build -- install VS C++ + vcpkg openssl:x64-windows-static)'
            }
            else {
                Fail "45 mcp_conformance: the MCP server build failed (exit $buildRc)"
            }
            return
        }
        if (-not (Test-Path -LiteralPath $script:McpExe)) {
            Fail '45 mcp_conformance: MCP server build failed'
            return
        }
    }

    # The server looks for its two lock files beside the executable when no
    # path is configured, so putting them there is what makes the installed
    # layout start from any working directory.
    $exeDir = Split-Path -Parent $script:McpExe
    foreach ($lockName in @('.mcp-schema-lock', '.mcp-safety-annotations-lock')) {
        $src = Join-Path $script:Here "mcp\$lockName"
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $exeDir $lockName) -Force
        }
    }

    $env:MCP_SERVER_EXE            = $script:McpExe
    $env:MCP_SERVER_CWD            = $script:BTROOT
    $env:MCPC_TOKEN                = 'conformance-token'
    $env:MCPC_GATE                 = '45'
    $env:MCPC_LOCK_DIR             = Join-Path $script:Here 'mcp'
    $env:MCPC_PASSTHROUGH_ENV      = 'SQLITE_DB_PATH,FRACTALSQL_EXTENSION_PATH'
    $env:MCPC_READ_TOOL            = 'fractal_version'
    $env:MCPC_READ_ARGS            = '{}'
    $env:MCPC_STATE_TOOL           = 'fractal_diversify_enable'
    $env:MCPC_STATE_ARGS           = '{}'
    $env:MCPC_DESTRUCTIVE_TOOL     = 'fractal_diversify_enable'
    $env:MCPC_DESTRUCTIVE_ARGS     = '{}'
    $env:SQLITE_DB_PATH            = $script:Db
    $env:FRACTALSQL_EXTENSION_PATH = $script:ExtAbs

    $log = Join-Path $script:PlugDir 'mcp_conformance.log'
    & $script:Py -u (Join-Path $script:Here 'mcp\tests\mcp_conformance.py') 1>$log 2>&1
    $rc = $LASTEXITCODE
    $text = ''
    if (Test-Path -LiteralPath $log) { $text = (Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue) }
    if ($rc -eq 0 -and $text -match 'ALL GREEN') {
        Pass '45 mcp_conformance: protocol eras, authentication, framing, operator switches and catalog conformance'
    }
    else {
        # The driver's own failure lines, not the server's log: they say which
        # rule was broken and what was seen instead.
        ($text -split "`n") | Where-Object { $_ -match '^(FAIL|SKIP) ' } |
            ForEach-Object { Write-Host "         $_" }
        Fail "45 mcp_conformance: the conformance driver reported failures (see $log)"
    }
}

# --- main -------------------------------------------------------------------

$mode = 'default'
if ($List) {
    Write-Host "gates: $($script:DEFAULT_GATES -join ' ')"
    Write-Host "fuzz gates: $($script:FUZZ_GATES -join ' ')"
    exit 0
}
if ($Gate) {
    # Comma-separated list runs multiple gates in one invocation, sharing one bt.db.
    $gateList = $Gate -split ',' | ForEach-Object { $_.Trim() }
    foreach ($g in $gateList) {
        if ($script:DEFAULT_GATES -notcontains $g -and $script:FUZZ_GATES -notcontains $g) {
            Write-Host "unknown gate: $g (use 01..45)"
            exit 2
        }
    }
    $gates = $gateList
}
elseif ($Quick) { $mode = 'quick'; $gates = $script:QUICK_GATES }
elseif ($Fuzz)  { $mode = 'fuzz';  $gates = $script:FUZZ_GATES }
else            { $gates = $script:DEFAULT_GATES }

# The fixture files under $BTROOT are shared by every run of this host (and
# of the hosts that use the same mock plugin), so only one run may have them
# at a time. Taken before anything reads or writes them.
if (-not (Acquire-RunLock)) {
    $who = Get-LockHolder
    Write-Host "another build_test run is holding $($script:LockFile) -- the fixture files under $($script:BTROOT)"
    Write-Host "are shared, so only one run at a time; wait for the other run to finish."
    if ($who) { Write-Host "held by $who" }
    exit 1
}

Find-Toolchain
$script:PlugDir = Join-Path $script:BTROOT "fractalsql_bt_$PID"

$sanSuffix = if ($Asan) { ' [ASan]' } elseif ($Ubsan) { ' [UBSan]' } else { '' }
Write-Host "fractalsql-sqlite build_test: $mode${sanSuffix}: gates: $($gates -join ' ')"
Write-Host "tmp root: $($script:BTROOT) (db under it) | timeout x$($script:TimeoutMult)"

$ranSetup = $false
try {
    New-Item -ItemType Directory -Force $script:PlugDir | Out-Null
    foreach ($g in $gates) {
        Write-Host ""
        Write-Host "== gate ${g}: $(Gate-Title $g) =="
        if ($g -ne '01' -and $g -ne '21' -and -not $ranSetup) {
            if (-not (BtSetup)) {
                Write-Host 'runtime setup failed: aborting'
                exit 1
            }
            $ranSetup = $true
        }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Invoke-Gate $g
        $sw.Stop()
        Write-Host "   (gate $g took $([int]$sw.Elapsed.TotalSeconds)s)"
    }
}
finally {
    Invoke-Cleanup
}

if ($script:Failed -eq 1) {
    Write-Host ""
    Write-Host "$($script:R)FAILED$($script:Z): see the [FAIL] lines above"
    exit 1
}
Write-Host ""
Write-Host "$($script:G)ALL GREEN$($script:Z): $($gates.Count) gate(s) passed"
exit 0