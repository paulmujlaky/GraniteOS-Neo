# Creates a VMware virtual machine from a built image.
# Usage: tools\vm.ps1 -Path D:\Neo\vm [-Version 20261228.1]
param(

	[Parameter(Mandatory)] [string] $Path,
	[string] $Version

)

$ErrorActionPreference = 'Stop'

if (-not $Version) {

	$Version = Get-Content "$PSScriptRoot\..\image\mkosi.version"

}

if (Test-Path $Path) {

	throw "$Path already exists."

}

New-Item -ItemType Directory $Path | Out-Null
$Path = (Resolve-Path $Path).Path
$disk = Join-Path $Path 'neo.vmdk'
$linuxDisk = wsl -d neo-build -u root -- wslpath ($disk -replace '\\', '/')

wsl -d neo-build -u root -- qemu-img convert -f raw -O vmdk "/var/lib/neo-build/$Version/neo_$Version.raw" $linuxDisk

if ($LASTEXITCODE) {

	throw 'Could not convert the image.'

}

$vmware = (Get-ItemProperty 'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation').InstallPath
& "$vmware\vmware-vdiskmanager.exe" -x 64GB $disk

if ($LASTEXITCODE) {

	throw 'Could not grow the disk.'

}

@"
config.version = "8"
virtualHW.version = "21"
displayName = "GraniteOS Neo"
guestOS = "other6xlinux-64"
firmware = "efi"
numvcpus = "4"
memsize = "4096"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
nvme0.present = "TRUE"
nvme0:0.present = "TRUE"
nvme0:0.fileName = "neo.vmdk"
ethernet0.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.virtualDev = "vmxnet3"
ethernet0.addressType = "generated"
usb_xhci.present = "TRUE"
sound.present = "TRUE"
sound.virtualDev = "hdaudio"
sound.autodetect = "TRUE"
mks.enable3d = "TRUE"
svga.graphicsMemoryKB = "2097152"
serial0.present = "TRUE"
serial0.fileType = "file"
serial0.fileName = "serial.log"
"@ | Out-File -Encoding ascii (Join-Path $Path 'neo.vmx')
