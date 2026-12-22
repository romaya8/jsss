package Spreadsheet::JSSS::Format::Role::Workbook;

use Moose::Role;

requires qw(open_directory store_directory);

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::Role::Workbook - the JSSS side of a conversion

=head1 SYNOPSIS

    package Spreadsheet::JSSS::Format::JSSS;
    use Moose;
    extends 'Spreadsheet::JSSS::Format';
    with 'Spreadsheet::JSSS::Format::Role::Workbook';

=head1 DESCRIPTION

A workbook directory or a workbook archive. The converter works on
directories only; the consuming class maps its form to one:

    my $dir = $format->open_directory($scratch);
    $format->store_directory($dir, $file);

C<open_directory> returns the path of a workbook directory with the
source's content, unpacking into the empty scratch directory C<$scratch> if
needed. C<store_directory> writes the validated workbook directory C<$dir>
as the target form to C<$file>, a temporary name chosen by the converter.
Both copy files byte for byte.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>

=cut
