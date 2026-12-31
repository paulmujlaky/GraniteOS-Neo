# Decisions

Versions are as of December 2026.

## Chosen

### Base: Arch Linux, pinned

Each image is built from one dated Arch snapshot that we have tested.

- **Why:** current Mesa, NVIDIA, wlroots, and SceneFX packages, simple packaging, and few defaults to undo.
- **Cost:** testing is ours, and urgent security fixes must be picked up between snapshots.
- **Not Fedora:** the best image tooling, but NVIDIA and some codecs come from third-party repositories.
- **Not Debian:** the longest support, but we would maintain our own newer graphics stack.
- **Not from scratch:** every package and security fix would be ours.

### Kernel: LTS

Use Arch's `linux-lts`, currently 6.18 and supported until December 2028. Kernel 7.3 is also LTS, until October 2028; move when Arch does.

- **Why:** fewer regressions, and fewer breaks in the NVIDIA module.
- **Cost:** hardware newer than the kernel may not work until the next LTS.

### System: whole images

- **Why:** updates are all-or-nothing and easy to undo, and every install is identical.
- **Cost:** users cannot add system packages. Apps come from Flathub and development tools live in a container.

### Compositor: Zig, wlroots, and SceneFX

wlroots 0.20 handles displays, input, and protocols. SceneFX 0.5 adds blur, shadows, and rounded corners.

- **Why:** full control over look and motion without writing display and protocol code.
- **Cost:** wlroots breaks its API between releases, so wlroots, SceneFX, and the Zig bindings must be upgraded together. SceneFX also replaces the wlroots renderer, so HDR has to wait.
- **Risk:** the Arch community carries a patch for wlroots on VMware's graphics driver. Test this first.

### Toolkit: new, in Zig

- **Why:** a clean fit for Wayland and GPU rendering, shared by the shell and every app.
- **Cost:** the largest single piece of work. Nothing visible is finished until it is.

### Browser: Ladybird

- **Why:** an independent engine, in keeping with the project.
- **Cost:** it is alpha software. Its developers expect crashes and broken sites, and make no security promises yet.
- **Delivery:** the official Flatpak, preinstalled but outside the image, because it releases about weekly.
- Review its state before the first release, and tell users plainly that it is alpha.

### Steam: in the image

- **Why:** better controller and overlay support than the Flatpak.
- **Cost:** a larger image, including 32-bit graphics drivers.

## Defaults

Not discussed in detail, and open to change.

- systemd, PipeWire, NetworkManager, BlueZ, and Flatpak portals run underneath. Settings controls them.
- Use the Zig version that the wlroots bindings target, currently 0.17.
- Test in VMware first, then on the i9-9900K / RTX 2060 desktop.

## Open

- **Image tools:** what builds the image, and what applies updates.
- **Root filesystem:** its format, and how the two system copies are laid out.
- **Hosting:** where images are published, and how they are signed.
- **Toolkit rendering:** Vulkan or OpenGL ES.
- **Redistribution:** confirm that Steam and NVIDIA's driver may be included in public images.
- **Secure Boot:** until supported, users must turn it off to boot Neo. Windows may then ask for a BitLocker recovery key, and some Windows games refuse to run. The installer must explain this, or Secure Boot must move into the first release.
- **Test hardware:** AMD graphics and laptops have no test machine yet.
