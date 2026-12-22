package Spreadsheet::JSSS::Format::Role::Writer;

use Moose::Role;

requires 'write_sheets', 'max_export_formula';

# The width argument of set_column in Spreadsheet::WriteExcel and
# Excel::Writer::XLSX for a width in the unit of the file. Both writers
# take the width without the 5 pixels of cell padding and store whole
# pixels of a 7-pixel digit, Spreadsheet::WriteExcel truncating them: the
# argument lies a quarter pixel above the pixel width, because
# (66 - 5) / 7 * 7 is just below 61 in binary64. Below 12 pixels both
# writers use 12 pixels per unit, where the quotient is exact.
sub writer_width {
    my ($class, $width) = @_;
    my $pixels = int($width * 7 + 0.5);
    $pixels = 1 if $pixels < 1;
    return $pixels >= 12 ? ($pixels - 4.75) / 7 : $pixels / 12;
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::Role::Writer - a spreadsheet format that can be exported

=head1 SYNOPSIS

    package Spreadsheet::JSSS::Format::XLSX;
    use Moose;
    extends 'Spreadsheet::JSSS::Format';
    with 'Spreadsheet::JSSS::Format::Role::Writer';
    sub write_sheets { ... }
    sub max_export_formula {8192}

=head1 DESCRIPTION

The consuming class implements C<write_sheets>:

    $format->write_sheets($sheets, $file);

It writes the L<Spreadsheet::JSSS::Convert::Sheet> objects to the file
C<$file>, a temporary name chosen by the converter, not to C<path>. It
returns an array reference of further losses that only this format has,
such as limits of the file format, or ends with
L<Spreadsheet::JSSS::Format/fail>.

The class method C<max_export_formula> returns the longest formula, in
characters of its A1 text, that the format holds. The export writes longer
formulas as their values and reports a loss.

=head1 METHODS

=head2 writer_width

    $out->set_column($first, $last, $format->writer_width($width));

Class method. Converts a column width in the unit of the file to the
argument of C<set_column> of Spreadsheet::WriteExcel and
Excel::Writer::XLSX, so that both store the nearest whole pixel width.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>

=cut
