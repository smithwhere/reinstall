$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$trans = Get-Content -Raw -LiteralPath (Join-Path $root 'trans.sh')

$loggingFunction = [regex]::Match($trans, '(?s)start_install_logging\(\) \{(?<body>.*?)\n\}')
if (-not $loggingFunction.Success) {
    throw 'Unified installer logging function is missing.'
}
$loggingBody = $loggingFunction.Groups['body'].Value
foreach ($pattern in @(
    ': >/reinstall\.log',
    'for console in \$\(get_ttys /dev/',
    'tail -n \+1 -f /reinstall\.log',
    'exec >>/reinstall\.log 2>&1'
)) {
    if ($loggingBody -notmatch $pattern) {
        throw "VNC-independent logging is missing expected pattern: $pattern"
    }
}
if ($loggingBody -match 'tee|exec > >\(') {
    throw 'Installer logging still depends on a tee or process-substitution writer.'
}

if ($trans -notmatch '(?s)trans\(\) \{.*?if \[ "\$distro" != "dd" \]; then\s*mod_motd\s*fi') {
    throw 'The DD installer must not display the /reinstall.log motd instruction.'
}

if ($trans -notmatch 'if \[ "\$distro" != "alpine" \] && \[ "\$distro" != "dd" \]; then\s*setup_web_if_enough_ram') {
    throw 'The DD installer must not start the web log viewer when file logging is disabled.'
}

Write-Output 'PASS: DD keeps its guards while installer logging is isolated from VNC/TTY failures.'
