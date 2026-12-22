package Spreadsheet::JSSS::SPc;

use strict;
use warnings;

use File::Spec;
use Sys::Path; # remove after install

sub _path_types {qw(
    prefix
    docdir
)};

sub prefix { Sys::Path->find_distribution_root(__PACKAGE__) };
sub docdir { File::Spec->catdir(__PACKAGE__->prefix, 'docs') };

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::SPc - installation paths of Spreadsheet::JSSS

=head1 SYNOPSIS

    use Spreadsheet::JSSS::SPc;
    my $docdir = Spreadsheet::JSSS::SPc->docdir;

=head1 DESCRIPTION

In a source checkout the paths point into the checkout. On install,
L<Module::Build::SysPath> replaces them with the system paths of
L<Sys::Path>. Use L<Spreadsheet::JSSS/docdir> for the documentation
directory of the distribution.

=head1 METHODS

=head2 prefix

The checkout root; after install, the prefix of L<Sys::Path>.

=head2 docdir

The parent of the documentation directory: F<docs> in a checkout, the
C<docdir> of L<Sys::Path> after install.

=head1 COPYRIGHT AND LICENSE

This software is Copyright (c) 2026 by Romaya.

This is free software, licensed under the MIT (X11) License. See the
F<LICENSE> file of the distribution.

=cut
