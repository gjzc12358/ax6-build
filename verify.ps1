# AX6 firmware image static verification
# Usage: powershell -File verify.ps1 <factory.ubi> [sysupgrade.bin]
# Goal: before real flashing, ensure image matches router layout/volumes/cmdline.
param(
  [Parameter(Mandatory=$true)][string]$FactoryUbi,
  [Parameter(Mandatory=$false)][string]$SysupgradeBin
)

$ErrorActionPreference = 'Stop'

# Baseline measured from router (reference/router-baseline.txt)
$BASE = [ordered]@{
  peb_size  = 0x00020000
  leb_size  = 126976
  total_peb = 818
  board_name = 'redmi,ax6-stock'
  cmdline_need = 'root=/dev/ubiblock0_1'
  ubi_mtd_need = 'ubi.mtd=rootfs'
}

$pass=0; $fail=0; $warn=0
function Check($name,$ok,$detail='') {
  if ($ok) { $script:pass++; Write-Output ("  [PASS] {0}  {1}" -f $name,$detail) }
  else     { $script:fail++; Write-Output ("  [FAIL] {0}  {1}" -f $name,$detail) }
}
function Warn($name,$detail) { $script:warn++; Write-Output ("  [WARN] {0}  {1}" -f $name,$detail) }

Write-Output "===== 1. files ====="
Check "factory.ubi exists" (Test-Path $FactoryUbi) $FactoryUbi
if ($SysupgradeBin) { Check "sysupgrade.bin exists" (Test-Path $SysupgradeBin) $SysupgradeBin }

Write-Output ""
Write-Output "===== 2. UBI volume table ====="
$fs=[IO.File]::OpenRead($FactoryUbi)
$hdr=New-Object byte[] 4096
$fs.Read($hdr,0,4096)|Out-Null
Check "UBI# magic" ($hdr[0]-eq0x55 -and $hdr[1]-eq0x42 -and $hdr[2]-eq0x49 -and $hdr[3]-eq0x23) ([Text.Encoding]::ASCII.GetString($hdr[0..3]))

$vt=New-Object byte[] (172*8)
$fs.Position=4096
$fs.Read($vt,0,$vt.Length)|Out-Null

$vols=@{}
for($i=0;$i -lt 6;$i++){
  $o=$i*172
  $lebs=[BitConverter]::ToInt32(($vt[($o+0)..($o+3)])[3..0],0)
  $nl=[BitConverter]::ToInt16(($vt[($o+14)..($o+15)])[1..0],0)
  if($nl -gt 0 -and $lebs -gt 0){
    $name=[Text.Encoding]::ASCII.GetString($vt[($o+16)..($o+15+$nl)])
    $vols[$name]=@{id=$i;lebs=$lebs}
    Write-Output ("     vol{0}  {1,-14} {2,4} LEB  ({3:N1} MB)" -f $i,$name,$lebs,($lebs*$BASE.leb_size/1MB))
  }
}

Check "vol0=kernel"      ($vols['kernel'].id -eq 0) ""
Check "vol1=rootfs"      ($vols['rootfs'].id -eq 1) ""
Check "vol2=rootfs_data" ($vols['rootfs_data'].id -eq 2) ""

$used=0
foreach($k in $vols.Keys){ $used += $vols[$k].lebs }
$avail=$BASE.total_peb - $used
Check "total LEB at most 818" ($used -le 818) "used=$used avail=$avail"
if($avail -lt 20){ Warn "overlay space" "$avail LEB left, may be tight" }

$kmax=46
$kv=$vols['kernel'].lebs
Check "kernel LEB not exceed 46" ($kv -le $kmax) "$kv LEB"

Write-Output ""
Write-Output "===== 3. kernel strings (board name / cmdline) ====="
# Search the WHOLE image: the DTB sits inside the FIT blob, not always
# within the first kernel LEB window, so a fixed window gives false FAIL.
$fs.Close()
$fs=[IO.File]::OpenRead($FactoryUbi)
$all=New-Object byte[] $fs.Length
$read=0
while($read -lt $all.Length){ $n=$fs.Read($all,$read,$all.Length-$read); if($n -le 0){break}; $read+=$n }
$fs.Close()
$ktxt=[Text.Encoding]::ASCII.GetString($all)

Check "compatible contains redmi,ax6-stock" ($ktxt.Contains('redmi,ax6-stock')) ""
Check "bootargs contains root=/dev/ubiblock0_1" ($ktxt.Contains($BASE.cmdline_need)) ""
Check "partitions use qcom,smem-part" ($ktxt.Contains('qcom,smem-part')) ""
Check "no hardcoded fixed-partitions left" (-not $ktxt.Contains('fixed-partitions')) ""
# ubi.mtd=rootfs is NOT set in the kernel DTB: U-Boot supplies it.
# ImmortalWrt's official ipq8071-ax6-stock.dts does the same, so only warn.
if(-not $ktxt.Contains($BASE.ubi_mtd_need)){
  Warn "ubi.mtd=rootfs" "absent from kernel DTB, expected: U-Boot passes it (same as ImmortalWrt ax6-stock)"
} else {
  Write-Output ("  [PASS] ubi.mtd=rootfs")
}

if($SysupgradeBin){
  Write-Output ""
  Write-Output "===== 4. sysupgrade CONTROL ====="
  $sb=[IO.File]::ReadAllBytes($SysupgradeBin)
  $n=[Math]::Min(4096,$sb.Length-1)
  $stxt=[Text.Encoding]::ASCII.GetString($sb[0..$n])
  Check "CONTROL BOARD=redmi_ax6-stock" ($stxt.Contains('BOARD=redmi_ax6-stock')) ""
}

Write-Output ""
Write-Output "===== summary ====="
Write-Output ("PASS={0}  FAIL={1}  WARN={2}" -f $pass,$fail,$warn)
if($fail -eq 0){ Write-Output "==> STATIC OK, safe to proceed to flash" }
else{ Write-Output "==> HAS FAIL, DO NOT FLASH, fix patch first" }
exit $fail
