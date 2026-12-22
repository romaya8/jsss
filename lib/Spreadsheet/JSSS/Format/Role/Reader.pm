package Spreadsheet::JSSS::Format::Role::Reader;

use Moose::Role;

requires 'read_sheets';

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::Role::Reader - a spreadsheet format that can be imported

=head1 SYNOPSIS

    package Spreadsheet::JSSS::Format::ODS;
    use Moose;
    extends 'Spreadsheet::JSSS::Format';
    with 'Spreadsheet::JSSS::Format::Role::Reader';
    sub read_sheets { ... }

=head1 DESCRIPTION

The consuming class implements C<read_sheets>:

    my $sheets = $format->read_sheets;

It returns an array reference of L<Spreadsheet::JSSS::Convert::Sheet>
objects in worksheet order, each with the losses found while reading. A
source it cannot read, or one beyond the resource limits, ends with
L<Spreadsheet::JSSS::Format/fail>.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>

=cut
