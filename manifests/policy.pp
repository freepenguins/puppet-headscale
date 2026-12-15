# @summary Renders the policy file and applies it without losing a working policy
#
# Kept apart from headscale::config because that class notifies the
# service: a policy change only needs the SIGHUP reload headscale
# supports, not a restart.
#
# A policy headscale rejects never replaces the one in use:
#
# * policy_mode 'file': the new file is checked with `headscale policy
#   check` against the running server before it replaces the old one
#   (`validate_cmd`), so a rejected policy fails the resource and leaves
#   the file, and what the server enforces, unchanged. On SIGHUP headscale
#   keeps its old policy in memory when the file is invalid but would not
#   start again with it. While the service isn't running (the first run)
#   there is no server to check against, so the file is written
#   unchecked.
# * policy_mode 'database': the file is only the source;
#   `headscale policy set` loads it into the database whenever it differs
#   from `headscale policy get`. headscale validates it and keeps the
#   stored policy when it rejects the new one, and the exec fails.
#
# In file mode the policy file is written before the service so a first
# start finds it, but the reload runs after the service and only when the
# running instance predates the policy file. The .deb's postinst starts
# headscale as soon as it is installed, and a SIGHUP sent to a process
# that has not yet installed its signal handler kills it (systemd counts
# that as a clean exit and restarts it later), which raced Puppet's own
# service start on the Debian family.
#
# @api private
class headscale::policy {
  assert_private()

  if $headscale::policy =~ NotUndef {
    $policy_file = "${headscale::config_dir}/policy.hujson"
    $service = $headscale::service_name
    $cli = shell_join([$headscale::binary_path, '-c', "${headscale::config_dir}/config.yaml"])

    $policy_content = $headscale::policy ? {
      Hash    => stdlib::to_json_pretty($headscale::policy),
      default => $headscale::policy,
    }

    if $headscale::policy_mode == 'file' {
      file { $policy_file:
        ensure       => file,
        owner        => 'root',
        group        => $headscale::group,
        mode         => $headscale::config_mode,
        content      => $policy_content,
        validate_cmd => "/bin/sh -c '! systemctl is-active --quiet ${service} || ${cli} policy check -f \"\$1\"' validate %",
        before       => Class['headscale::service'],
        notify       => Exec['headscale-reload-policy'],
      }

      # A service (re)started after the policy was written has already
      # read it, so only an instance older than the file is reloaded.
      exec { 'headscale-reload-policy':
        command     => "systemctl reload ${service}",
        path        => ['/bin', '/usr/bin'],
        provider    => shell,
        refreshonly => true,
        onlyif      => [
          "systemctl is-active --quiet ${service}",
          "test $(stat -c %Y ${policy_file}) -gt $(date -d \"$(systemctl show -p ActiveEnterTimestamp --value ${service})\" +%s)",
        ],
        require     => Class['headscale::service'],
      }
    } else {
      file { $policy_file:
        ensure  => file,
        owner   => 'root',
        group   => $headscale::group,
        mode    => $headscale::config_mode,
        content => $policy_content,
      }

      # `policy get` prints the stored policy plus a newline; $(...) drops
      # trailing newlines on both sides. The CLI needs the running server.
      exec { 'headscale-set-policy':
        command   => "${cli} policy set -f ${policy_file}",
        unless    => "test \"$(${cli} policy get 2>/dev/null)\" = \"$(cat ${policy_file})\"",
        path      => ['/bin', '/usr/bin'],
        provider  => shell,
        logoutput => true,
        tries     => 3,
        try_sleep => 5,
        require   => [File[$policy_file], Class['headscale::service']],
      }
    }
  }
}
