use strict;
use warnings;
use IO::Socket::SSL qw(SSL_VERIFY_PEER);

my ($sendemail, $hostname) = splice @ARGV, 0, 2;
my $password = <STDIN>;
defined($sendemail) && defined($hostname) && defined($password) or die "Missing SMTP credentials\n";
chomp $password;
$password ne '' or die "Missing SMTP password\n";

# sendemail passes the SMTP password in @ARGV and disables verification in
# some releases. Keep the password in this process and enforce peer checks.
push @ARGV, '-xp', $password;
IO::Socket::SSL::set_args_filter_hack(sub {
    my ($is_server, $options) = @_;
    return if $is_server;
    delete $options->{SSL_version};
    $options->{SSL_verify_mode} = SSL_VERIFY_PEER;
    $options->{SSL_verifycn_name} = $hostname;
    $options->{SSL_verifycn_scheme} = 'smtp';
    $options->{SSL_hostname} = $hostname;
    $options->{SSL_ca_file} = '/etc/ssl/certs/ca-certificates.crt';
});
do $sendemail;
die $@ || $! || "sendemail did not report its final status\n";
