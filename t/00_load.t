use strict;
use warnings;
use Test::More;
use Path::Tiny qw(path);

my $lib = path('lib');
my @modules;
$lib->visit(
    sub {push @modules, $_->relative($lib)->stringify =~ s{/}{::}gr =~ s/\.pm\z//r if /\.pm\z/},
    {recurse => 1},
);
use_ok($_) for sort @modules;
done_testing;
