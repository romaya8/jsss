use strict;
use warnings;
use Test::More;
use Test::CPAN::Meta;
use CPAN::Meta;

plan skip_all => 'META.yml missing; run ./Build distmeta first' unless -f 'META.yml';
meta_spec_ok('META.yml');

# Module::Build reads meta_merge as META spec 1.4 unless it declares
# version 2, and then drops the version 2 resource hashes silently.
my $resources = CPAN::Meta->load_file('META.json')->resources;
is($resources->{repository}{web}, 'https://github.com/romaya8/jsss', 'META.json repository');
is($resources->{bugtracker}{web}, 'https://github.com/romaya8/jsss/issues', 'META.json bugtracker');

done_testing;
