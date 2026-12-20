# SUSE's openQA tests
#
# Copyright SUSE LLC
# SPDX-License-Identifier: FSFAP

# Packages: flatpak
# Summary: Upstream flatpak tests
# Maintainer: QE-C team <qa-c@suse.de>

use Mojo::Base 'containers::basetest', -signatures;
use testapi;
use serial_terminal qw(select_serial_terminal);
use utils;
use Utils::Architectures;
use containers::bats;

my $version;
my $installed_tests = "/usr/share/installed-tests/Flatpak";
my $log_dir = "/var/tmp/flatpak-logs";
my $tap_dir = "/var/tmp/flatpak-tap";

# These tests are unit tests of the flatpak sources. They do not use the installed flatpak.
my @unit_tests = qw(testapp testcommon test-context test-dbus-utils test-exports test-instance test-locale-utils test-ref-utils);

sub setup {
    my $self = shift;

    # Packages to run the tests
    my @pkgs = qw(attr dbus-1 desktop-file-utils flatpak fuse3 glib2-tools glycin-loaders gnome-desktop-testing gpg2 gtk3-tools
      libcap-progs openssl polkit python3 shared-mime-info socat xdg-dbus-proxy xdg-desktop-portal);
    # Packages to build the tests. We need glibc-devel-static for the apply-extra-static tests.
    push @pkgs, qw(bison gcc glibc-devel-static meson pkg-config python3-pyparsing);
    push @pkgs, map { "'pkgconfig($_)'" } qw(appstream dconf fuse3 gdk-pixbuf-2.0 gio-unix-2.0 gpgme json-glib-1.0
      libarchive libcap libcurl libseccomp libsystemd libxml-2.0 libzstd ostree-1 polkit-agent-1 wayland-client
      wayland-protocols wayland-scanner xau);
    $self->setup_pkgs(@pkgs);
    install_tap2junit;

    # flatpak is for unprivileged users. Always run the tests as a normal user.
    switch_to_user;

    $version = script_output q(flatpak --version | awk '{ print $2 }');
    record_info("flatpak version", $version);

    patch_sources "flatpak", $version, "tests";

    # Build the installed tests. They use the installed flatpak, its helpers in /usr/libexec and libflatpak.
    my @meson_opts = qw(
      --prefix=/usr
      -Dinstalled_tests=true
      -Dsystem_bubblewrap=/usr/bin/bwrap
      -Dsystem_dbus_proxy=/usr/bin/xdg-dbus-proxy
      -Ddocbook_docs=disabled
      -Dgir=disabled
      -Dgtkdoc=disabled
      -Dmalcontent=disabled
      -Dman=disabled
      -Dselinux_module=disabled
    );
    run_command "meson setup build @meson_opts", timeout => 300;
    run_command "ninja -C build", timeout => 1200;
    run_command "meson install -C build --destdir /var/tmp/flatpak-destdir", timeout => 300;

    # Install only the tests. Do not replace the installed flatpak.
    switch_to_root;
    run_command "cp -a /var/tmp/flatpak-destdir/usr/libexec/installed-tests /usr/libexec/";
    run_command "cp -a /var/tmp/flatpak-destdir/usr/share/installed-tests /usr/share/";
    run_command "rm -f " . join(" ", map { "$installed_tests/$_.test" } @unit_tests);
    switch_to_user;
}

sub run {
    my $self = shift;
    select_serial_terminal;
    $self->setup;

    my @xfails = ();

    run_command "rm -rf $log_dir $tap_dir && mkdir -p $log_dir $tap_dir";
    # make-test-runtime.sh copies the libraries that ldd reports into the test runtime. With libopenssl3-x86-64-v3
    # installed, ldd reports libssl.so.3.5.3 instead of libssl.so.3 and socat fails to start in the sandbox.
    # Disabling AVX2 makes glibc skip the x86-64-v3 libraries.
    my $env = is_x86_64 ? "GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX2" : "";
    run_timeout_command "$env gnome-desktop-testing-runner --tap --parallel=0 --timeout=600 --log-directory=$log_dir Flatpak &> flatpak.tap", no_assert => 1, timeout => 3600;
    upload_logs "flatpak.tap", failok => 1, log_name => "flatpak.tap.txt";
    script_run "tar -C $log_dir -zcf flatpak-logs.tgz .";
    upload_logs "flatpak-logs.tgz", failok => 1;

    # The log of each test has its TAP output. Convert the logs to JUnit XML.
    # The suite name is the test name, e.g. "Flatpak_test-run@user,deltas.wrap.test.txt" -> "test-run@user,deltas.wrap"
    # tap2junit uses the file name without the extension as the suite name.
    # A test that stops early has an error testcase for the missing or wrong TAP plan.
    run_command qq(for f in $log_dir/Flatpak_*.test.txt; do n=\${f#$log_dir/Flatpak_}; cp "\$f" "$tap_dir/\${n%.test.txt}.tap"; done);
    run_command "tap2junit -o /var/tmp/flatpak.xml $tap_dir/*.tap";
    patch_junit "flatpak", $version, "/var/tmp/flatpak.xml", @xfails;
    parse_extra_log(XUnit => "/var/tmp/flatpak.xml", timeout => 180);

    # Also use the result of each test from the runner, e.g. if a test timed out
    my @failed = split /\n/, script_output("grep '^not ok' flatpak.tap", proceed_on_failure => 1);
    foreach my $failed (@failed) {
        record_info("FAIL", $failed, result => 'fail');
        $self->result('fail');
    }
}

sub post_fail_hook {
    bats_post_hook;
}

sub post_run_hook {
    bats_post_hook;
}

1;
