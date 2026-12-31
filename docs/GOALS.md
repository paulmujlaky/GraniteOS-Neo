# Goals/Requirements

The first release is for everyday PC users, including people moving from Windows. No normal task may need a terminal.

## System

- Boot through UEFI on x86_64 PCs and in VMware.
- Ship the system as one read-only image. Every user runs exactly what was tested.
- Update by switching to a new image, keeping the previous one bootable.
- Return to the previous image automatically when a new one fails to boot.
- Keep user files, settings, and apps separate from the image, so updates never touch them.
- Install from USB with a graphical installer, beside an existing OS and without overwriting its data.
- Support multiple accounts, login, administrator privileges, and screen locking.

## Desktop

- Start from the GraniteOS 3 layout: slim top bar, floating dock, and launcher.
- Provide floating windows, snapping to halves and quarters by pointer and keyboard, and workspaces.
- Provide notifications, quick settings, a window switcher, clipboard history, and screenshots.
- Keep the graphite look and Quartz, the frosted material behind bars, menus, and windows.
- Offer dark (default) and light themes with a choice of accents. Third-party apps follow the theme where they can.
- Support multiple displays, fractional scaling, and variable refresh rate.
- Run Wayland apps, and X11 apps through Xwayland.

## Apps

- Provide every GraniteOS 3 app: Files, Settings, Terminal, Editor, Viewer, Monitor, Player, Drawing, Calculator, Clock, Calendar, Screenshots, Weather, Radio, and Requests.
- Provide Software, which finds, installs, updates, and removes Flathub apps.
- Preinstall Ladybird as the default browser. Other browsers are available in Software.
- Build Steam into the image, with Proton, controllers, and fullscreen games that bypass compositing.
- Provide a writable Arch container for development tools, reachable from Terminal.

## Hardware

- Support desktops and laptops from about 2018 onward: Intel 8th generation, AMD Ryzen and Radeon RX, NVIDIA GTX 16 / RTX 20, and newer.
- Support SATA and NVMe storage, Ethernet, Wi-Fi, Bluetooth, audio, webcams, and USB devices.
- Support laptop battery, suspend, lid, brightness, and touchpad gestures.
- List a model as supported only after testing on that model. VM results cover virtual devices only.

## Quality

- Every screen is finished before it ships: aligned, consistent, and free of layout shift.
- Text is short and plain, and appears only where the interface does not already make the point.
- Animation follows input immediately and never delays it.
- A crash in the shell or an app does not end the session or close other apps.
- Set targets for idle memory, boot time, and image size once the first image runs.

## Code

- Write the compositor, toolkit, shell, and apps in Zig.
- Reuse no GraniteOS 1, 2, or 3 source code. They are references for look and behavior.
- Use existing Linux components and libraries wherever they do the job.

## Later

- Disk encryption.
- Secure Boot.
- Screen reader, input methods, right-to-left text, and translations. The toolkit must leave room for these.
- HDR.
- Older NVIDIA cards.
- ARM and Apple Silicon.
