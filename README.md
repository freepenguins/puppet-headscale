# puppet-headscale

A fork of [miharp-headscale](https://github.com/miharp/puppet-headscale)
0.1.1 by Michael Harp, published as `freepenguins-headscale` with Puppet 7
support. See [Upgrading from miharp-headscale](#upgrading-from-miharp-headscale).

## Table of Contents

1. [Description](#description)
1. [Setup](#setup)
1. [Usage](#usage)
1. [Reference](#reference)
1. [Limitations](#limitations)
1. [Upgrading from miharp-headscale](#upgrading-from-miharp-headscale)
1. [Development](#development)

## Description

Installs and configures [headscale](https://headscale.net/), the
self-hosted implementation of the Tailscale control server, following
the [official installation guide](https://headscale.net/stable/setup/install/official/):

* on Debian 12+ and Ubuntu 22.04+, downloads the official `.deb` from
  the GitHub releases page and installs it with dpkg; the package
  creates the `headscale` user and ships the systemd unit
* on the RedHat family (and any other Linux), downloads the official
  release binary into a versioned path linked from `/usr/bin/headscale`,
  and manages the `headscale` system user and a hardened systemd unit
  (the upstream unit); raising `version` upgrades in place
* on Arch Linux, installs the `headscale` package from the `extra`
  repository; the RedHat family can also use the community
  [COPR](https://copr.fedorainfracloud.org/coprs/jonathanspw/headscale/)
  with `install_method => 'package'` and `manage_repo => true`
* renders `/etc/headscale/config.yaml` from parameters that mirror the
  upstream example configuration, with `override_options` deep-merged
  over it for anything without a dedicated parameter (OIDC, PostgreSQL,
  tuning)
* optionally renders a policy file (ACLs, grants, SSH) and reloads
  headscale when it changes
* manages the `headscale` systemd service

The module's responsibility is the headscale server. It does **not**
manage a reverse proxy, TLS certificates (beyond headscale's built-in
Let's Encrypt client), DERP servers or the Tailscale clients; pair it
with an nginx or Caddy module for a production deployment. For the
clients, [blockops/tailscale](https://forge.puppet.com/modules/blockops/tailscale)
installs Tailscale and enrols the node against headscale when given the
login server and a pre-authentication key:

```puppet
class { 'tailscale':
  auth_key   => Sensitive('<pre-auth key>'),
  up_options => { 'login-server' => 'https://headscale.example.com' },
}
```

## Setup

### What headscale affects

* The `headscale` package (`.deb`, distribution package) or the release
  binary under `/opt/headscale` (`install_dir`) with `/usr/bin/headscale`
  (`binary_path`) linked to the current version
* The `headscale` system user and group on binary installs
  (`manage_user`)
* `/etc/headscale/config.yaml` (`config_dir`), owned by root and the
  `headscale` group, mode 0640, since it may contain OIDC or database
  secrets, and `/etc/headscale/policy.hujson` when `policy` is set
* `/var/lib/headscale` (`data_dir`), holding the private keys, the SQLite
  database and the Let's Encrypt cache
* `/etc/systemd/system/headscale.service` on binary installs, or a
  drop-in for the packaged unit that opens `data_dir` in the unit's
  sandbox
* The `headscale` service
* With `manage_repo => true` on the RedHat family, the `headscale`
  yum repository

### Beginning with headscale

```puppet
class { 'headscale':
  server_url      => 'https://headscale.example.com',
  listen_addr     => '127.0.0.1:8080',
  trusted_proxies => ['127.0.0.1/32'],
  dns_base_domain => 'tailnet.example.com',
}
```

This installs headscale with the OS default install method, listening
on localhost for a TLS-terminating reverse proxy on the same host, with
MagicDNS names under `tailnet.example.com`. `dns_base_domain` must be
different from the `server_url` domain.

Register the first node with a pre-authentication key:

```console
headscale users create alice
headscale preauthkeys create --user alice --reusable --expiration 1h
tailscale up --login-server https://headscale.example.com --authkey <key>
```

## Usage

### Serving TLS directly with Let's Encrypt

Without a reverse proxy, headscale can obtain its own certificate. It
then needs to listen on port 443 (the managed unit grants
`CAP_NET_BIND_SERVICE`) and, for the HTTP-01 challenge, port 80:

```puppet
class { 'headscale':
  server_url               => 'https://headscale.example.com',
  listen_addr              => '0.0.0.0:443',
  tls_letsencrypt_hostname => 'headscale.example.com',
  acme_email               => 'admin@example.com',
  dns_base_domain          => 'tailnet.example.com',
}
```

### Access control policy

`policy` is rendered to `/etc/headscale/policy.hujson` and headscale is
reloaded (not restarted) when it changes. A hash is rendered as JSON;
pass a string to write HuJSON with comments verbatim:

```puppet
class { 'headscale':
  server_url      => 'https://headscale.example.com',
  dns_base_domain => 'tailnet.example.com',
  policy          => {
    'tagOwners' => { 'tag:server' => ['alice@'] },
    'grants'    => [
      { 'src' => ['autogroup:member'], 'dst' => ['tag:server'], 'ip' => ['22', '443'] },
    ],
  },
}
```

A policy headscale rejects never replaces the one in use, and the run
reports the failure:

* `policy_mode => 'file'` (default): the new file is checked with
  `headscale policy check` against the running server before it replaces
  the old one, so a rejected policy leaves the file as it was. (On SIGHUP
  headscale keeps its old policy in memory when the file is invalid, but
  it wouldn't start again with that file.) On the first run, before the
  service runs, there's no server to check against and the file is
  written unchecked.
* `policy_mode => 'database'`: the module writes the same file as the
  source and loads it with `headscale policy set` whenever it differs from
  `headscale policy get`; headscale keeps the stored policy when it
  rejects the new one. Without `policy`, the database policy is left to
  the headscale CLI.

### Users

`users` creates headscale users (tailnet owners) that don't exist yet,
through the running server's CLI, after the service. They're never
changed or removed:

```yaml
headscale::users:
  ops: {}
  svc.backup:
    display_name: 'Backup service'
    email: 'backup@example.com'
```

### Settings without a parameter

`override_options` is deep-merged over the generated configuration, so
any key of the [upstream configuration](https://headscale.net/stable/ref/configuration/)
can be set:

```puppet
class { 'headscale':
  server_url       => 'https://headscale.example.com',
  dns_base_domain  => 'tailnet.example.com',
  override_options => {
    'oidc'   => {
      'issuer'          => 'https://sso.example.com',
      'client_id'       => 'headscale',
      'client_secret'   => 'supersecret',
      'allowed_domains' => ['example.com'],
    },
    'tuning' => { 'node_store_batch_size' => 200 },
  },
}
```

### Pinning and upgrading

`version` selects the release for the `deb` and `binary` install
methods and defaults to a recent release. Raising it downloads the new
release and restarts the service; binary installs keep the previous
binary in `install_dir` for rollback. Downloads are checked against the
SHA-256 from the release's `checksums.txt`: the module data has the
default version's sums in `release_checksums`, so when raising `version`
add the new release's entries in Hiera (they merge with the module's):

```yaml
headscale::version: '0.30.0'
headscale::release_checksums:
  '0.30.0':
    headscale_0.30.0_linux_amd64.deb: '<sha256 from checksums.txt>'
```

`download_checksum` overrides it for a single file, and is the only
check for a `download_url` mirror.

For `install_method => 'package'`, pin with `package_ensure` instead.

### Binary installs on the Debian family

The install method defaults per OS (`deb` on the Debian family,
`package` on Arch Linux, `binary` elsewhere) but can be forced:

```puppet
class { 'headscale':
  install_method  => 'binary',
  manage_user     => true,
  server_url      => 'https://headscale.example.com',
  dns_base_domain => 'tailnet.example.com',
}
```

## Reference

See [REFERENCE.md](REFERENCE.md), generated with
[puppet-strings](https://github.com/puppetlabs/puppet-strings):

```console
bundle exec rake strings:generate:reference
```

## Limitations

* Debian 12/13, Ubuntu 22.04/24.04, the RedHat family (RHEL, Rocky,
  AlmaLinux, Oracle Linux, CentOS Stream) 9/10 and Arch Linux, on amd64
  and arm64 (the architectures headscale publishes releases for), with
  Puppet 7 and 8. This fork is covered by unit tests only (Puppet 7.34
  and 8.10); upstream ran Beaker acceptance tests on Debian 12 and
  AlmaLinux 9 for 0.1.1.
* headscale only publishes `.deb` packages; the RedHat family defaults
  to the release binary. The COPR repository used with `manage_repo`
  is maintained by the community and can lag behind upstream releases.
* The configuration is rendered in full from the module's parameters.
  Local edits to `config.yaml` are overwritten; use `override_options`.
  Upstream configuration keys change between headscale minor releases,
  so check the release notes when raising `version` across a minor.
* `config.yaml` is not validated at catalog time. `headscale configtest`
  initialises the server as the calling user, which would create the
  private keys as root, so the module does not run it as a
  `validate_cmd`; a broken configuration surfaces as a failed service
  start.
* The module does not open firewall ports (443, 80 for HTTP-01, and
  UDP 3478 for the embedded DERP server) or manage SELinux policy.
* PostgreSQL is discouraged upstream and the module only writes the
  connection settings (`database_postgres`); it does not create the
  database.

## Upgrading from miharp-headscale

The classes, parameters and their defaults are miharp-headscale 0.1.1's,
except:

* Puppet 7 (>= 7.0.0 < 9.0.0) is supported; puppetlabs-stdlib must be
  9.x.
* `users` creates headscale users.
* A policy headscale rejects no longer replaces the one in use: file mode
  checks it with `headscale policy check` first, and database mode loads
  `policy` with `headscale policy set`.
* The default `version` is 0.29.8, and downloads are verified against
  the release's SHA-256 by default (`release_checksums`).

Replace `mod 'miharp-headscale'` with `freepenguins-headscale` in the
Puppetfile; the class names and Hiera keys (`headscale::*`) stay the same.

## Development

Run the unit tests, lint and validation with PDK 3.4.0, or with Bundler:

```console
bundle install
bundle exec rake syntax lint metadata_lint rubocop
bundle exec rake spec
PUPPET_GEM_VERSION='~> 8.10.0' bundle exec rake spec   # Puppet 8
```

Upstream's Beaker acceptance suite (voxpupuli-acceptance) isn't carried
over.

## Credits

Written by Michael Harp as
[miharp-headscale](https://github.com/miharp/puppet-headscale)
(Apache-2.0); maintained here by freepenguins.
