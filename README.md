![GraniteOS-Neo](./assets/header.png)

A clean, fresh, and practical Linux-based operating system. Part of the GraniteOS project.

## Design

- Arch Linux base, shipped as whole, tested system images with rollback
- LTS kernel with long-term support and security updates
- Custom Wayland compositor, toolkit, shell, and apps, written in Zig
- Third-party apps from Flathub, with Steam built in
- Ladybird as the default browser
- x86_64 desktops and laptops from about 2018 onward

## Status

Early. The image boots to a text login in VMware, updates itself, and rolls back from a broken update. There is no desktop yet.

## Build

Needs Windows with WSL, and about 20 GB free.

Install the build host once:

```powershell
wsl --install archlinux --name neo-build --location D:\Neo\wsl --no-launch
wsl -d neo-build -u root -- bash tools/setup
```

Build the image into `/var/lib/neo-build` inside WSL:

```powershell
wsl -d neo-build -u root -- bash tools/build
```

Add a version and `--profile dev` for a test image, with the account `neo`, password `neo`, a serial console, and updates from a local folder:

```powershell
wsl -d neo-build -u root -- bash tools/build 20261228.1 --profile dev
```

The version is the Arch snapshot date and a build number. The default is in `image/mkosi.version`.

## Run

Create a VMware machine from the last build, then open `neo.vmx`:

```powershell
powershell -ExecutionPolicy Bypass -File tools\vm.ps1 -Path D:\Neo\vm
```

To update a test image, build a higher version, copy its `.root.raw`, `.efi` and `SHA256SUMS` files to `/var/lib/neo/updates` on the machine, then run:

```sh
sudo /usr/lib/systemd/systemd-sysupdate update --reboot
```

To go back by hand, hold Space during startup and pick the older version.
