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

Early. The image boots to a text login in VMware, updates itself, and rolls back from a broken update.

The compositor runs Wayland and X11 apps with snapping, workspaces, and several displays. It is tested in QEMU, not yet in VMware or on real hardware. There is no shell, so only test images start it.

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

Add a version and `--profile dev` for a test image. It starts the desktop with a terminal, and has the account `neo`, password `neo`, a serial console, and updates from a local folder:

```powershell
wsl -d neo-build -u root -- bash tools/build 20261228.1 --profile dev
```

The version is the Arch snapshot date and a build number. The default is in `image/mkosi.version`.

To work on the compositor alone, use Zig 0.17 with the packages `pango`, `scenefx`, `wayland-protocols`, and `wlroots0.20`. It opens in a window under another Wayland desktop:

```sh
zig build test
zig build run -- foot
```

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

## Use

| Keys | Action |
| --- | --- |
| Super + arrows | Snap to halves and quarters, maximize, restore, or minimize |
| Super + Shift + arrows | Move the window to the next display |
| Ctrl + Super + Left or Right | Switch workspace |
| Ctrl + Super + Shift + Left or Right | Switch workspace and take the window along |
| Alt + Tab | Switch window |
| Alt + F4 | Close the window |
| Ctrl + Alt + T | Open a terminal, in test images |
| Ctrl + Alt + F2 | Text login. Ctrl + Alt + F1 returns |

Drag a title bar to a display's edge or corner to snap, and double-click it to maximize.

`wlr-randr`, in test images, changes resolution, scale, and position, and switches displays off and on.
