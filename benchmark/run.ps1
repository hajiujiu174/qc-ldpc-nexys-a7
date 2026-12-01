param(
    [ValidateSet('build', 'sim', 'program')]
    [string]$Mode = 'build',
    [string]$VivadoRoot = $env:XILINX_VIVADO,
    [string]$Bitstream,
    [string]$CableSerial = ''
)
$ErrorActionPreference = 'Stop'
if (!$VivadoRoot) {
    $vivado = Get-Command vivado.bat -ErrorAction SilentlyContinue
    if (!$vivado) { throw 'Specify -VivadoRoot or set XILINX_VIVADO to your Vivado installation.' }
    $VivadoRoot = Split-Path (Split-Path $vivado.Source -Parent) -Parent
}
$vroot=(Resolve-Path -LiteralPath $VivadoRoot).Path.Replace('\', '/')
$toolDir="$vroot/bin/unwrapped/win64.o"
$env:XILINX_VIVADO=$vroot
$env:RDI_APPROOT=$vroot
$env:HDI_APPROOT=$vroot
$env:RDI_DATADIR="$vroot/data"
$env:RDI_LIBDIR="$vroot/lib/win64.o"
$env:RDI_BINDIR="$vroot/bin"
$env:RDI_PLATFORM='win64'
$env:RDI_OPT_EXT='.o'
$env:TCL_LIBRARY="$vroot/tps/tcl/tcl8.6"
$env:PATH="$vroot/bin;$vroot/lib/win64.o;$vroot/tps/win64/jre21.0.1_12/bin/server;$vroot/tps/win64/jre21.0.1_12/bin;$env:PATH"
$env:RT_LIBPATH="$vroot/scripts/rt/data"
$env:RT_TCL_PATH="$vroot/scripts/rt/base_tcl/tcl"
$env:SYNTH_COMMON=$env:RT_LIBPATH

$project = Split-Path -Parent $PSScriptRoot
$results = Join-Path $project 'results'
$work = Join-Path ([IO.Path]::GetTempPath()) ('qc_benchmark_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
Write-Host "Vivado working directory: $work"

function Invoke-Tool([string]$Name, [string[]]$ToolArguments) {
    & "$toolDir/$Name.exe" @ToolArguments
    if ($LASTEXITCODE -ne 0) { throw "$Name exited with code $LASTEXITCODE. Files: $work" }
}

if ($Mode -eq 'program') {
    if (!$Bitstream) { $Bitstream = Join-Path $results 'qc_ldpc_benchmark.bit' }
    $Bitstream = (Resolve-Path -LiteralPath $Bitstream).Path
    $hash = (Get-FileHash -LiteralPath $Bitstream).Hash
    Copy-Item -LiteralPath $Bitstream -Destination (Join-Path $work 'image.bit')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'program.tcl') -Destination $work
    $reservation = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $reservation.Start()
    try { $port = $reservation.LocalEndpoint.Port } finally { $reservation.Stop() }
    $serverOptions = @{
        FilePath = "$toolDir/hw_server.exe"
        ArgumentList = @("-stcp:127.0.0.1:$port", '-p0', '-I60')
        WindowStyle = 'Hidden'
        PassThru = $true
        RedirectStandardOutput = "$work/hw.log"
        RedirectStandardError = "$work/hw.err.log"
    }
    $hw = Start-Process @serverOptions
    Push-Location -LiteralPath $work
    try {
        $listening = $false
        for ($attempt = 0; $attempt -lt 40 -and !$listening -and !$hw.HasExited; $attempt++) {
            $client = [Net.Sockets.TcpClient]::new()
            try {
                $client.Connect('127.0.0.1', $port)
                $listening = $true
            } catch [Net.Sockets.SocketException] {
                Start-Sleep -Milliseconds 100
            } finally { $client.Dispose() }
        }
        if (!$listening) { throw "JTAG service did not start. Files: $work" }
        $selector = if ($CableSerial) { $CableSerial } else { '-' }
        Invoke-Tool 'vivado' @('-mode', 'batch', '-source', 'program.tcl', '-nojournal',
                                '-log', 'program.log', '-tclargs', $port, $selector, $hash)
        $name = (Get-Item -LiteralPath $Bitstream).BaseName
        $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
        Copy-Item -LiteralPath 'program.log' -Destination (Join-Path $results "${name}_jtag_${stamp}.log")
    } finally {
        Pop-Location
        if (!$hw.HasExited) { Stop-Process -InputObject $hw }
        $hw.Dispose()
    }
    return
}

$env:PYTHONDONTWRITEBYTECODE = '1'
& python (Join-Path $project 'experiments.py') vectors $work
if ($LASTEXITCODE -ne 0) { throw "Vector generation failed. Files: $work" }
$rtl = Join-Path $project 'rtl'
Copy-Item -LiteralPath (Join-Path $rtl 'qc_ldpc_decoder.sv'),
    (Join-Path $rtl 'uart_tx.v') -Destination $work
Copy-Item -Path (Join-Path $PSScriptRoot '*.sv'), (Join-Path $PSScriptRoot '*.xdc'),
    (Join-Path $PSScriptRoot 'build.tcl') -Destination $work

Push-Location -LiteralPath $work
try {
    if ($Mode -eq 'sim') {
        Invoke-Tool 'xvlog' @('uart_tx.v')
        Invoke-Tool 'xvlog' @('-sv', 'qc_ldpc_decoder.sv', 'qc_ldpc_benchmark.sv', 'tb_benchmark.sv')
        Invoke-Tool 'xelab' @('tb_benchmark', '-s', 'qc_benchmark_sim')
        Invoke-Tool 'xsim' @('qc_benchmark_sim', '-runall')
        if (!(Select-String -LiteralPath 'xsim.log' -Pattern '^BENCH_SIM_PASS$' -Quiet)) {
            throw "Benchmark simulation did not pass. Files: $work"
        }
        Copy-Item -LiteralPath 'xsim.log' -Destination (Join-Path $results 'benchmark_sim.log')
    } else {
        Invoke-Tool 'vivado' @('-mode', 'batch', '-source', 'build.tcl', '-nojournal')
        Copy-Item -LiteralPath 'qc_ldpc_benchmark.bit', 'benchmark_timing.rpt',
            'benchmark_utilization.rpt', 'benchmark_drc.rpt' -Destination $results
    }
} finally { Pop-Location }
