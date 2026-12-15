# @summary Creates headscale users that don't exist yet
#
# The headscale CLI talks to the running server over its unix socket, so
# this runs after the service; right after a (re)start the socket may not
# be up yet, hence the retries. Users are never renamed, changed or
# removed.
#
# @api private
class headscale::users {
  assert_private()

  $bin = $headscale::binary_path
  $config = "${headscale::config_dir}/config.yaml"

  $headscale::users.each |$name, $user| {
    $options = [
      $user['display_name'] ? { undef => [], default => ['--display-name', $user['display_name']] },
      $user['email'] ? { undef => [], default => ['--email', $user['email']] },
    ].flatten

    exec { "headscale-user-${name}":
      command   => shell_join([$bin, '-c', $config, 'users', 'create', $name] + $options),
      unless    => "${shell_join([$bin, '-c', $config, 'users', 'list', '--name', $name, '-o', 'json-line'])} | grep -qF '\"name\":\"${name}\"'",
      path      => ['/bin', '/usr/bin'],
      provider  => shell,
      tries     => 3,
      try_sleep => 5,
    }
  }
}
