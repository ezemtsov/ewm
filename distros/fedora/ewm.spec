# Stripping would ship a module that no test ran.
%global debug_package %{nil}
%global __os_install_post %{nil}

Name:           ewm
Version:        26.12
Release:        1%{?dist}
Summary:        Modern, fast Linux desktop environment based on Emacs
License:        GPL-3.0-or-later
URL:            https://codeberg.org/ezemtsov/ewm
Source0:        %{url}/releases/download/v%{version}/ewm-%{_arch}.tar.gz
ExclusiveArch:  x86_64 aarch64

Requires:       dbus
Requires:       emacs
Requires:       mesa-dri-drivers
Requires:       mesa-libEGL
Requires:       systemd
Requires:       xwayland-satellite
Recommends:     brightnessctl
Recommends:     gnome-keyring
Recommends:     pipewire
Recommends:     wireplumber
Recommends:     xdg-desktop-portal-gnome
Recommends:     xdg-desktop-portal-gtk

%description
EWM is a Wayland compositor that runs inside Emacs. Applications live in
buffers, and Emacs windows, frames and key bindings manage them.

%prep
%setup -q -c

%install
cp -a usr %{buildroot}

%files
%{_bindir}/ewm
%{_bindir}/ewm-session
%{_prefix}/lib/ewm
%{_prefix}/lib/systemd/user/ewm.service
%{_prefix}/lib/systemd/user/ewm-shutdown.target
%{_datadir}/emacs/site-lisp/ewm
%{_datadir}/wayland-sessions/ewm.desktop
%{_datadir}/xdg-desktop-portal/ewm-portals.conf
