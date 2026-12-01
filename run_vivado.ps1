param(
    [ValidateSet('sim', 'bitstream')]
    [string]$Mode = 'sim',
    [string]$VivadoRoot = $env:XILINX_VIVADO
)

$ErrorActionPreference = 'Stop'
if (!$VivadoRoot) {
    $vivado = Get-Command vivado.bat -ErrorAction SilentlyContinue
    if (!$vivado) { throw 'Specify -VivadoRoot or set XILINX_VIVADO to your Vivado installation.' }
    $VivadoRoot = Split-Path (Split-Path $vivado.Source -Parent) -Parent
}
$VivadoRoot = (Resolve-Path -LiteralPath $VivadoRoot).Path.Replace('\', '/')
$toolBin = Join-Path $VivadoRoot 'bin/unwrapped/win64.o'
$env:XILINX_VIVADO = $VivadoRoot
$env:RDI_APPROOT = $VivadoRoot
$env:HDI_APPROOT = $VivadoRoot
$env:RDI_DATADIR = "$VivadoRoot/data"
$env:RDI_LIBDIR = "$VivadoRoot/lib/win64.o"
$env:RDI_BINDIR = "$VivadoRoot/bin"
$env:RDI_PLATFORM = 'win64'
$env:RDI_OPT_EXT = '.o'
$env:TCL_LIBRARY = "$VivadoRoot/tps/tcl/tcl8.6"
$env:RT_LIBPATH = "$VivadoRoot/scripts/rt/data"
$env:RT_TCL_PATH = "$VivadoRoot/scripts/rt/base_tcl/tcl"
$env:SYNTH_COMMON = $env:RT_LIBPATH
$java = Get-ChildItem -LiteralPath (Join-Path $VivadoRoot 'tps/win64') -Directory -Filter 'jre21*' |
    Select-Object -First 1 -ExpandProperty FullName
$toolPaths = @($env:RDI_BINDIR, $env:RDI_LIBDIR)
if ($java) { $toolPaths += (Join-Path $java 'bin/server'), (Join-Path $java 'bin') }
$env:PATH = ($toolPaths + $env:PATH) -join ';'
$root = $PSScriptRoot
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('qc_ldpc_' + [guid]::NewGuid().ToString('N'))
$results = Join-Path $root 'results'
New-Item -ItemType Directory -Path $work -ErrorAction Stop | Out-Null
New-Item -ItemType Directory -Path $results -Force | Out-Null

function Invoke-VivadoTool([string]$Name, [string[]]$ToolArgs) {
    $command = Join-Path $toolBin ($Name + '.exe')
    if (!(Test-Path -LiteralPath $command -PathType Leaf)) { throw "Vivado tool not found: $command" }
    & $command @ToolArgs
    if ($LASTEXITCODE -ne 0) { throw "$Name failed with exit code $LASTEXITCODE. Files: $work" }
}

$env:PYTHONDONTWRITEBYTECODE = '1'
& python (Join-Path $root 'experiments.py') vectors $work
if ($LASTEXITCODE -ne 0) { throw "Vector generation failed. Files: $work" }
Copy-Item -Path (Join-Path $root 'rtl\*') -Destination $work
Write-Host "Vivado working directory: $work"

Push-Location -LiteralPath $work
try {
    if ($Mode -eq 'sim') {
        Copy-Item -LiteralPath (Join-Path $root 'sim\tb_qc_ldpc.sv') -Destination $work
        Invoke-VivadoTool 'xvlog' @('-sv', 'qc_ldpc_decoder.sv', 'qc_ldpc_selftest.sv', 'tb_qc_ldpc.sv')
        Invoke-VivadoTool 'xelab' @('tb_qc_ldpc', '-s', 'qc_ldpc_sim')
        Invoke-VivadoTool 'xsim' @('qc_ldpc_sim', '-runall')
        if (!(Select-String -LiteralPath 'xsim.log' -SimpleMatch 'ALL_PASS' -Quiet)) {
            throw "Simulation did not report ALL_PASS. Files: $work"
        }
        Copy-Item -LiteralPath 'xsim.log' -Destination (Join-Path $results 'rtl_sim.log')
    } else {
        Copy-Item -LiteralPath (Join-Path $root 'build.tcl') -Destination $work
        Invoke-VivadoTool 'vivado' @('-mode', 'batch', '-source', 'build.tcl')
        Copy-Item -LiteralPath 'qc_ldpc_selftest.bit', 'timing.rpt', 'drc.rpt', 'utilization.rpt' -Destination $results
    }
} finally {
    Pop-Location
}
