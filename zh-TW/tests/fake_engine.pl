#!/usr/bin/perl
# 假的 UA Mixer Engine，測試用。讀的時候去問真的引擎，寫的只改自己這份，所以真的 Apollo 完全不會動，也不會開到 48V。
# 用法：fake_engine.pl 4711，然後設 UAD_PORT=4711 再跑要測的程式。每次寫入會印出來。
use strict; use warnings; use IO::Socket::INET; use IO::Select; use JSON::PP; $| = 1; my $port = shift || 4711; my $J = JSON::PP->new->utf8->allow_nonref;
my $real = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => 4710) or die "真的引擎沒有開\n"; my ($rb, %n, %sub, %buf) = ('');
sub node { my $p = shift; return $n{$p} if $n{$p}; syswrite $real, "get $p\0"; my $end = time + 5;
    while (time < $end) { while ($rb =~ s/\A([^\0]*)\0//) { my $j = eval { $J->decode($1) } or next; return $n{$p} = $j->{data} || {} if ($j->{path} // '') eq $p } sysread $real, my $x, 262144 or die; $rb .= $x } return {} }
sub prop { my ($p, $k) = $_[0] =~ m{^(.*)/([^/]+)/value$} or return; return node(length $p ? $p : '/')->{properties}{$k} }
sub out { my ($c, $p, $d) = @_; my $m = $J->encode({ path => $p, data => $d }) . "\0"; while (length $m) { my $w = syswrite $c, $m or return; substr $m, 0, $w, '' } }
my $l = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => $port, Listen => 5, ReuseAddr => 1) or die "連接埠被占用\n"; my $s = IO::Select->new($l); $SIG{PIPE} = 'IGNORE'; print "ready\n";
while (my @r = $s->can_read) { for my $c (@r) {
    if ($c == $l) { $s->add($l->accept); next } unless (sysread $c, my $x, 262144) { $s->remove($c); delete $sub{$_}{$c} for keys %sub; delete $buf{$c}; close $c; next } else { $buf{$c} .= $x }
    while ($buf{$c} =~ s/\A([^\0]*)\0//) { my ($v, $p, $t) = split / /, $1, 3; if ($v eq 'set') {
            my $q = prop($p) or next; my $y = $q->{type} // ''; $q->{value} = $y eq 'bool' ? ($t eq 'true' ? JSON::PP::true : JSON::PP::false) : $y =~ /int|float/ ? $t + 0 : $t; print "set $p $t\n"; out($_, $p, $q->{value}) for values %{ $sub{$p} || {} } }
        elsif ($v eq 'subscribe') { $sub{$p}{$c} = $c; my $q = prop($p); out($c, $p, $q->{value}) if $q }
        elsif ($v eq 'get') { my $q = prop($p); out($c, $p, $q ? $q->{value} : node($p)) } } } }
