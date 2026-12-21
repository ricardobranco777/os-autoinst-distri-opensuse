# SUSE's openQA tests
#
# Copyright SUSE LLC
# SPDX-License-Identifier: FSFAP

# Packages: buildkit
# Summary: Upstream buildkit tests
# Maintainer: QE-C team <qa-c@suse.de>

use Mojo::Base 'containers::basetest', -signatures;
use testapi;
use serial_terminal qw(select_serial_terminal);
use version_utils;
use version;
use utils;
use Utils::Architectures;
use containers::bats;

my $version;
my $mirror_dir = "/var/tmp/buildkit-registry-mirror";

sub setup {
    my $self = shift;
    # The tests use the installed buildkitd and buildctl found in PATH
    my @pkgs = qw(buildkit containerd distribution-registry go1.27 openssl runc);
    $self->setup_pkgs(@pkgs);
    install_gotestsum;

    record_info "buildkit package info", script_output("rpm -qi buildkit");
    record_info "buildkitd go version", script_output("go version -m \$(command -v buildkitd)");

    $version = script_output q(buildkitd --version | awk '{ print $3 }');
    $version = "v$version" if ($version !~ /^v/);
    record_info "buildkit version", $version;

    patch_sources "buildkit", $version, "client";

    # Make the local registry started by the tests a pull-through proxy backed by our mirror.
    # The framework does not write its own config.yaml when one already exists.
    my $registry = get_var("REGISTRY", "3.126.238.126:5000");
    run_command "mkdir -p $mirror_dir/data";
    write_sut_file("$mirror_dir/config.yaml", <<END_YAML);
version: 0.1
loglevel: debug
storage:
    filesystem:
        rootdirectory: $mirror_dir/data
http:
    addr: 127.0.0.1:0
proxy:
    remoteurl: http://$registry
END_YAML
}

sub run {
    my $self = shift;
    select_serial_terminal;
    $self->setup;
    select_serial_terminal;

    my %env = (
        BUILDKIT_REGISTRY_MIRROR_DIR => $mirror_dir,
        TZ => "UTC",
    );
    my $env = join " ", map { "$_=\"$env{$_}\"" } sort keys %env;

    my @xfails = (
        # XXX These fail for unknown reasons (proxy networking, registry push, etc) and are not important right now:
        "github.com/moby/buildkit/client::TestIntegration",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration",
        "github.com/moby/buildkit/client::TestIntegration/TestBridgeNetworkingDNSNoRootless/worker=oci/netmode=dns",
        "github.com/moby/buildkit/client::TestIntegration/TestBridgeNetworkingDNSNoRootless/worker=containerd/netmode=dns",
        "github.com/moby/buildkit/client::TestIntegration/TestBuildExportWithForeignLayer/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestBuildExportWithForeignLayer/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestBuildExportWithForeignLayer/worker=oci/propagate=1",
        "github.com/moby/buildkit/client::TestIntegration/TestBuildExportWithForeignLayer/worker=containerd/propagate=1",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkDefaultEgressNoRootless/worker=oci/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkDefaultEgressNoRootless/worker=containerd/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkDefaultEgressNoRootless/worker=oci/netmode=default",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkDefaultEgressNoRootless/worker=containerd/netmode=default",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkGatewayExecEnvNoRootless/worker=oci/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkGatewayExecEnvNoRootless/worker=containerd/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkModesNoRootless/worker=oci/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkModesNoRootless/worker=containerd/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkNoRootless/worker=oci/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestProxyNetworkNoRootless/worker=containerd/netmode=bridge",
        "github.com/moby/buildkit/client::TestIntegration/TestZstdRegistryCacheImportExport/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestZstdRegistryCacheImportExport/worker=containerd",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestInsecureDevicesWhitelist/worker=oci/frontend=builtin/security.insecure=granted",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestInsecureDevicesWhitelist/worker=containerd/frontend=builtin/security.insecure=granted",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestInsecureDevicesWhitelist/worker=oci/frontend=client/security.insecure=granted",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestInsecureDevicesWhitelist/worker=containerd/frontend=client/security.insecure=granted",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestExportedHistory/worker=containerd/frontend=builtin",
        # These need to pull images through the registry mirror, which returns 500 or 404 errors
        "github.com/moby/buildkit/client::TestCompatibilityIntegration",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestImageExporterCompatibilityVersion/worker=containerd",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestImageExporterCompatibilityVersion/worker=oci",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestImageExporterCompatibilityVersionProvenance/worker=containerd",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestImageExporterCompatibilityVersionProvenance/worker=oci",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestOCIExporterCompatibilityVersion/worker=containerd",
        "github.com/moby/buildkit/client::TestCompatibilityIntegration/TestOCIExporterCompatibilityVersion/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestImageBlobSource/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestImageBlobSource/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestOCILayoutBlobSource/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestOCILayoutBlobSource/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestSourcePolicy/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestSourcePolicy/worker=containerd/1",
        "github.com/moby/buildkit/client::TestIntegration/TestSourcePolicy/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestSourcePolicy/worker=oci/1",
        # XXX These fail for unknown reasons
        "github.com/moby/buildkit/client::TestIntegration/TestCacheExportCacheDeletedContent/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestCacheExportCacheDeletedContent/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestRawSocketMount/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestRawSocketMount/worker=oci",
        # These build for another platform, which needs qemu-user binfmt support
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=containerd/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=containerd/frontend=builtin/warntype=progress#08",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=containerd/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=containerd/frontend=client/warntype=progress#08",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=oci/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=oci/frontend=builtin/warntype=progress#08",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=oci/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestConsistentInstructionCasing/worker=oci/frontend=client/warntype=progress#08",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestMultiPlatformProvenance/worker=containerd/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestMultiPlatformProvenance/worker=containerd/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestMultiPlatformProvenance/worker=oci/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestMultiPlatformProvenance/worker=oci/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=builtin/warntype=progress#02",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=builtin/warntype=progress#03",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=client/warntype=progress#02",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=containerd/frontend=client/warntype=progress#03",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=builtin",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=builtin/warntype=progress#02",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=builtin/warntype=progress#03",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=client",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=client/warntype=progress#02",
        "github.com/moby/buildkit/frontend/dockerfile::TestIntegration/TestUnmatchedVars/worker=oci/frontend=client/warntype=progress#03",
        # azurite, silo and mc are not installed
        "github.com/moby/buildkit/client::TestIntegration/TestBasicAzblobCacheImportExport/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestBasicAzblobCacheImportExport/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestBasicS3CacheImportExport/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestBasicS3CacheImportExport/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestUncompressedS3CacheImportExport/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestUncompressedS3CacheImportExport/worker=containerd",
        "github.com/moby/buildkit/client::TestIntegration/TestZstdS3CacheImportExport/worker=oci",
        "github.com/moby/buildkit/client::TestIntegration/TestZstdS3CacheImportExport/worker=containerd",
    );

    my $tags = script_output "cat frontend/dockerfile/release/mainline/tags", proceed_on_failure => 1;
    my $tags_opt = $tags ? "-tags \"$tags\"" : "";

    run_timeout_command "$env gotestsum --junitfile buildkit.xml --format standard-verbose --packages='./client ./frontend/dockerfile' -- -v -timeout 55m $tags_opt &> buildkit.txt", no_assert => 1, timeout => 3600;
    upload_logs "buildkit.txt", failok => 1;
    die "Testsuite failed" if script_run("test -s buildkit.xml");
    patch_junit "buildkit", $version, "buildkit.xml", @xfails;
    parse_extra_log(XUnit => "buildkit.xml", timeout => 180);
}

sub cleanup {
    script_run "pkill buildkitd";
}

sub post_fail_hook {
    bats_post_hook;
    cleanup;
}

sub post_run_hook {
    bats_post_hook;
    cleanup;
}

1;
