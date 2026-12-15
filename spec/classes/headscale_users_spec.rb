# frozen_string_literal: true

require 'spec_helper'

describe 'headscale' do
  on_supported_os.each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }

      it { is_expected.to have_exec_resource_count(0) }
      it { is_expected.to contain_class('headscale::users') }

      context 'with users' do
        let(:params) do
          {
            users: {
              'ops' => {},
              'svc.backup' => { 'display_name' => 'Backup service', 'email' => 'backup@example.com' },
            },
          }
        end

        it { is_expected.to compile.with_all_deps }

        it 'creates a missing user through the running server' do
          is_expected.to contain_exec('headscale-user-ops').with(
            command: '/usr/bin/headscale -c /etc/headscale/config.yaml users create ops',
            unless: %q(/usr/bin/headscale -c /etc/headscale/config.yaml users list --name ops -o json-line | grep -qF '"name":"ops"'),
            provider: 'shell', tries: 3, try_sleep: 5
          ).that_requires('Class[headscale::service]')
        end

        it 'passes the display name and email, quoted' do
          is_expected.to contain_exec('headscale-user-svc.backup').with_command(
            '/usr/bin/headscale -c /etc/headscale/config.yaml users create svc.backup --display-name Backup\ service --email backup@example.com',
          )
        end
      end

      context 'with an invalid user name' do
        let(:params) { { users: { 'Ops; rm -rf /' => {} } } }

        it { is_expected.to compile.and_raise_error(%r{users}) }
      end
    end
  end
end
