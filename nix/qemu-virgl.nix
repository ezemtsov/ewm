# QEMU that renders the guest GPU with Mesa from this nixpkgs, the host GL stack may link another glibc.
{
  stdenv,
  qemu_kvm,
  mesa,
  symlinkJoin,
  makeWrapper,
}:
symlinkJoin {
  name = "qemu-virgl";
  paths = [ qemu_kvm ];
  nativeBuildInputs = [ makeWrapper ];
  postBuild = ''
    wrapProgram $out/bin/qemu-system-${stdenv.hostPlatform.qemuArch} \
      --set __EGL_VENDOR_LIBRARY_DIRS ${mesa}/share/glvnd/egl_vendor.d \
      --set LIBGL_DRIVERS_PATH ${mesa}/lib/dri \
      --set GBM_BACKENDS_PATH ${mesa}/lib/gbm
  '';
}
