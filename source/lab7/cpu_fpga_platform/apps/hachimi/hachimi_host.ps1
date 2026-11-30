#requires -Version 5.1
<#
.SYNOPSIS
  Run the FPGA CPU Yonex Hachimi demo without Python.

.DESCRIPTION
  This is only a UART loader and UTF-8 terminal. Both pictures are generated
  from data1/data2 in FPGA SRAM and transmitted by the RV32I CPU. Only the
  Minisys 4x4 keypad can trigger the open-mouth frame; PC characters are not
  forwarded to the program.

  Example:
    powershell -ExecutionPolicy Bypass -File fpga\hachimi_host.ps1 -Port COM5 -Verify

  -SelfTest waits for one physical keypad press and checks both original frame
  sizes and the software delay. Ctrl-] stops the CPU and exits.
#>
[CmdletBinding()]
param(
    [string]$Port = "COM5",
    [string]$Hex = "",
    [int]$Baud = 115200,
    [switch]$Verify,
    [switch]$SelfTest,
    [switch]$InitialOnly
)

if ([string]::IsNullOrWhiteSpace($Hex)) {
    $Hex = Join-Path $PSScriptRoot "hachimi_mem.hex"
}

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding -ArgumentList $false

# hachimi.c uses ESC[2J and ESC[H. Enable Windows Console virtual-terminal mode
# so those CPU-generated strings clear the screen and return the cursor home.
try {
    Add-Type -Namespace HachimiConsole -Name NativeMethods -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern System.IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetConsoleMode(System.IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetConsoleMode(System.IntPtr hConsoleHandle, uint dwMode);
'@
    $stdout = [HachimiConsole.NativeMethods]::GetStdHandle(-11)
    $mode = 0
    if ([HachimiConsole.NativeMethods]::GetConsoleMode($stdout, [ref]$mode)) {
        [void][HachimiConsole.NativeMethods]::SetConsoleMode($stdout, $mode -bor 0x0004)
    }
}
catch {
    Write-Warning "Could not enable terminal control sequences: $($_.Exception.Message)"
}

$script:ser = New-Object System.IO.Ports.SerialPort
$script:ser.PortName = $Port
$script:ser.BaudRate = $Baud
$script:ser.DataBits = 8
$script:ser.Parity = [System.IO.Ports.Parity]::None
$script:ser.StopBits = [System.IO.Ports.StopBits]::One
$script:ser.ReadTimeout = 50
$script:ser.WriteTimeout = 3000
$script:ser.Encoding = New-Object System.Text.UTF8Encoding -ArgumentList $false

function Read-Exact {
    param([int]$Count)
    $buffer = New-Object byte[] $Count
    $offset = 0
    $deadline = [DateTime]::UtcNow.AddSeconds(4)
    while ($offset -lt $Count) {
        if ([DateTime]::UtcNow -gt $deadline) {
            throw "UART receive timeout: got $offset of $Count byte(s)."
        }
        try {
            $buffer[$offset] = [byte]$script:ser.ReadByte()
            $offset++
        }
        catch [System.TimeoutException] {
        }
    }
    return ,$buffer
}

function Wait-Ack {
    param([string]$Operation)
    $reply = Read-Exact -Count 1
    if ($reply[0] -ne 0x4B) {
        throw "$Operation failed: expected ACK 0x4B, got 0x$($reply[0].ToString('X2'))."
    }
}

function Stop-Cpu {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $script:ser.DiscardInBuffer()
        $script:ser.Write([byte[]]@(0x1D), 0, 1)
        $deadline = [DateTime]::UtcNow.AddMilliseconds(700)
        while ([DateTime]::UtcNow -lt $deadline) {
            try {
                if ($script:ser.ReadByte() -eq 0x4B) { return }
            }
            catch [System.TimeoutException] {
            }
        }
    }
    throw "CPU stop failed: no bridge ACK after three attempts."
}

function Write-Word {
    param([int]$Address, [uint32]$Value)
    if ($Address -lt 0 -or $Address -gt 0x7FFF) {
        throw ("Address 0x{0:X} is outside the 32 KB FPGA window." -f $Address)
    }
    $packet = New-Object byte[] 7
    $packet[0] = 0x57
    $packet[1] = [byte]($Address -band 0xFF)
    $packet[2] = [byte](($Address -shr 8) -band 0xFF)
    $bytes = [BitConverter]::GetBytes([uint32]$Value)
    for ($i = 0; $i -lt 4; $i++) { $packet[3 + $i] = $bytes[$i] }
    $script:ser.Write($packet, 0, $packet.Length)
    Wait-Ack -Operation ("Write at 0x{0:X4}" -f $Address)
}

function Read-Word {
    param([int]$Address)
    $packet = [byte[]]@(0x52, [byte]($Address -band 0xFF),
                        [byte](($Address -shr 8) -band 0xFF))
    $script:ser.Write($packet, 0, $packet.Length)
    return [BitConverter]::ToUInt32((Read-Exact -Count 4), 0)
}

function Read-HexImage {
    param([string]$Path)
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $index = 0
    $lineNumber = 0
    foreach ($raw in [System.IO.File]::ReadLines($Path)) {
        $lineNumber++
        $line = $raw
        $comment = $line.IndexOf("//")
        if ($comment -ge 0) { $line = $line.Substring(0, $comment) }
        $comment = $line.IndexOf("#")
        if ($comment -ge 0) { $line = $line.Substring(0, $comment) }
        foreach ($token in ($line -split '\s+')) {
            if ([string]::IsNullOrWhiteSpace($token)) { continue }
            if ($token.StartsWith("@")) {
                $index = [Convert]::ToInt32($token.Substring(1), 16)
                continue
            }
            if ($index -lt 0 -or $index -ge 8192) {
                throw "HEX line $lineNumber is outside the 8192-word FPGA window."
            }
            $entries.Add([PSCustomObject]@{
                Index = $index
                Value = [Convert]::ToUInt32($token, 16)
            })
            $index++
        }
    }
    if ($entries.Count -eq 0) { throw "No words found in HEX file: $Path" }
    return $entries
}

try {
    $image = Read-HexImage -Path $Hex
    Write-Host "Opening $Port at $Baud baud; loading $($image.Count) words ..."
    $script:ser.Open()
    Stop-Cpu

    foreach ($entry in $image) {
        Write-Word -Address ($entry.Index * 4) -Value $entry.Value
    }
    Write-Host "Download complete."

    if ($Verify) {
        $bad = 0
        foreach ($entry in $image) {
            $actual = Read-Word -Address ($entry.Index * 4)
            if ($actual -ne $entry.Value) {
                Write-Host ("VERIFY FAIL @0x{0:X4}: expected 0x{1:X8}, got 0x{2:X8}" -f `
                            ($entry.Index * 4), $entry.Value, $actual)
                $bad++
            }
        }
        if ($bad -ne 0) { throw "Verification failed: $bad word(s) differ." }
        Write-Host "Verify passed ($($image.Count) words)."
    }

    $script:ser.Write([byte[]]@(0x47), 0, 1)
    Wait-Ack -Operation "CPU start"
    Write-Host "FPGA CPU running. Press a 4x4 keypad key; Ctrl-] stops the CPU."
    Write-Host "Every picture character below is transmitted by the FPGA CPU.`n"

    if ($InitialOnly) {
        $capture = New-Object System.Text.StringBuilder
        $newlines = 0
        $deadline = [DateTime]::UtcNow.AddSeconds(20)
        while ($newlines -lt 48 -and [DateTime]::UtcNow -lt $deadline) {
            $chunk = $script:ser.ReadExisting()
            if ($chunk.Length -gt 0) {
                [Console]::Write($chunk)
                [void]$capture.Append($chunk)
                for ($i = 0; $i -lt $chunk.Length; $i++) {
                    if ($chunk[$i] -eq [char]10) { $newlines++ }
                }
            }
            else { Start-Sleep -Milliseconds 5 }
        }
        $frame = $capture.ToString()
        $esc = [char]27
        if ($newlines -ne 48 -or $frame.Length -ne 4903 -or
            -not $frame.Contains("$esc[2J$esc[H")) {
            throw "Initial frame check failed: $newlines lines, $($frame.Length) characters; expected 48 lines and 4903 characters."
        }
        Write-Host "`n[INITIAL TEST] PASSED: reset/home plus all 48 original data1 lines."
        return
    }

    if ($SelfTest) {
        $readFrame = {
            param([int]$Newlines, [double]$TimeoutSeconds)
            $capture = New-Object System.Text.StringBuilder
            $count = 0
            $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
            while ([DateTime]::UtcNow -lt $deadline) {
                $chunk = $script:ser.ReadExisting()
                if ($chunk.Length -gt 0) {
                    [Console]::Write($chunk)
                    [void]$capture.Append($chunk)
                    for ($i = 0; $i -lt $chunk.Length; $i++) {
                        if ($chunk[$i] -eq [char]10) { $count++ }
                    }
                    if ($count -ge $Newlines) { return $capture.ToString() }
                }
                else { Start-Sleep -Milliseconds 5 }
            }
            throw "Self-test timeout waiting for a $Newlines-line frame."
        }

        $esc = [char]27
        $frame = & $readFrame -Newlines 48 -TimeoutSeconds 20
        if ($frame.Length -ne 4903 -or
            -not $frame.Contains("$esc[2J$esc[H")) {
            throw "Initial data1 mismatch: expected 4903 characters including reset/home and CR/LF."
        }
        Write-Host "`n[SELF-TEST] Exact-size initial data1 frame received."
        Write-Host "[SELF-TEST] Press any Minisys 4x4 keypad key now ..."

        $frame = & $readFrame -Newlines 47 -TimeoutSeconds 60
        if ($frame.Length -ne 4797 -or -not $frame.Contains("$esc[H")) {
            throw "Open data2 mismatch: expected 4797 characters including home and CR/LF."
        }
        Write-Host "`n[SELF-TEST] Exact-size keypad-triggered data2 frame received."
        $started = [DateTime]::UtcNow

        $frame = & $readFrame -Newlines 48 -TimeoutSeconds 15
        if ($frame.Length -ne 4899 -or -not $frame.Contains("$esc[H")) {
            throw "Returned data1 mismatch: expected 4899 characters including home and CR/LF."
        }
        $elapsed = ([DateTime]::UtcNow - $started).TotalSeconds
        if ($elapsed -lt 6.0 -or $elapsed -gt 12.0) {
            throw ("Self-test recovery time out of range: {0:F3} s." -f $elapsed)
        }
        Write-Host ("`n[SELF-TEST] data1 returned after {0:F3} s including UART output." -f $elapsed)
        Write-Host "[SELF-TEST] PASSED: original frames, physical keypad, CPU delay, no Python."
        return
    }

    $running = $true
    while ($running) {
        $text = $script:ser.ReadExisting()
        if ($text.Length -gt 0) { [Console]::Write($text) }
        if ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ([int]$key.KeyChar -eq 0x1D) { $running = $false }
            # All other PC keys are deliberately ignored: keypad-only trigger.
        }
        if ($text.Length -eq 0) { Start-Sleep -Milliseconds 5 }
    }
}
finally {
    if ($script:ser.IsOpen) {
        try { Stop-Cpu } catch { Write-Warning $_.Exception.Message }
        $script:ser.Close()
    }
}
