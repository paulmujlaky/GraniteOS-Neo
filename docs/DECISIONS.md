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

### Image tools: mkosi and systemd-sysupdate

mkosi builds the image from the pinned snapshot. systemd-sysupdate installs updates, and systemd-boot picks the version to start.

- **Why:** both come with or beside systemd, so there is little of our own to maintain. The same version always builds to identical bytes.
- **Cost:** every update downloads a full image, about 2.4 GB. systemd still marks sysupdate as experimental, so retest it with each systemd release.
- **Not bootc or OSTree:** smaller downloads, but Arch is not an official target.
- **Not Btrfs snapshots:** we would write the update and rollback logic ourselves.

### Disk layout: two system partitions and one for data

| Partition | Size | Contents |
| --- | --- | --- |
| Boot | 1 GB | systemd-boot and one kernel file per version |
| System A and B | 10 GB each | Read-only EROFS image |
| Data | The rest | Btrfs, with `/home` and `/var` |

- The image holds only the boot partition and system A. The first boot creates the rest.
- Changes to `/etc` are kept in `/var/lib/etc` and laid over the image's copy. A changed file hides later versions of it from updates.
- A new version gets three tries. A try counts as good once login and networking are up. After three failures, the previous version starts.
- **Limit:** a freeze restarts by itself only on machines with a hardware watchdog. VMware has none.

### Compositor: Zig, wlroots, and SceneFX

wlroots 0.20 handles displays, input, and protocols. SceneFX 0.5 adds blur, shadows, and rounded corners.

- **Why:** full control over look and motion without writing display and protocol code.
- **Cost:** wlroots breaks its API between releases, so wlroots, SceneFX, and the Zig bindings must be upgraded together. SceneFX also replaces the wlroots renderer, so HDR has to wait.
- **VMware:** its graphics driver reports an error when wlroots test-imports an app's buffer, and wlroots then disconnects the app. Arch users patch wlroots for this. Neo skips the test through wlroots' own API instead. This worked against a simulated fault; real VMware is still to be tested.
- **VMware limit:** resizing the VMware window does not change the display mode, because wlroots ignores that event. Set the mode with `wlr-randr`.
- The scene draws what windows hide, because Quartz blurs it. Only a fullscreen app removes what is behind it, and its frames can then go straight to the display.

### Title bars: Neo's, unless the app insists

Apps that say they draw their own title bar keep it, with Neo's corners and shadow. Apps that ask for one, and X11 apps, get Neo's.

- **Why:** windows look alike wherever the app allows it, and GTK apps do not get two title bars.
- **Cost:** GTK apps with header bars keep their own look.

### Workspaces: dynamic, across all displays

Every display switches at once. There is always one empty workspace at the end, and others close when they empty.

- **Why:** nothing to set up, and a workspace stays one task even on two displays.

### Scaling and refresh rate

- A new display starts at its native resolution and highest refresh rate, with a scale picked from its size in steps of 25%.
- X11 apps are drawn at 100% and enlarged, so they are soft on scaled displays.
- Variable refresh rate is on only while a fullscreen app is in front, because some displays flicker when it varies on a desktop.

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
- Title bars use Nimbus Sans, the free Helvetica match in `gsfonts`.
- Neo's programs are built inside the image build, without debug information, because that differs between builds.
- Test in VMware first, then on the i9-9900K / RTX 2060 desktop.

## Open

- **Hosting:** where images are published, and how they are signed. Until then, only test images can update, from an unsigned local folder.
- **Toolkit rendering:** Vulkan or OpenGL ES.
- **Redistribution:** confirm that Steam and NVIDIA's driver may be included in public images.
- **Secure Boot:** until supported, users must turn it off to boot Neo. Windows may then ask for a BitLocker recovery key, and some Windows games refuse to run. The installer must explain this, or Secure Boot must move into the first release.
- **Test hardware:** AMD graphics and laptops have no test machine yet.
