package Spreadsheet::JSSS::Diagnostic;

use Moose;

has file      => (is => 'ro', isa => 'Str', required => 1);
has line      => (is => 'ro', isa => 'Maybe[Int]');
has column    => (is => 'ro', isa => 'Maybe[Str]');
has worksheet => (is => 'ro', isa => 'Maybe[Str]');
has cell      => (is => 'ro', isa => 'Maybe[Str]');
has severity  => (is => 'ro', isa => 'Str', required => 1);
has message   => (is => 'ro', isa => 'Str', required => 1);

sub is_error {$_[0]->severity eq 'error'}

sub as_string {
    my ($self) = @_;
    my $location = $self->file;
    if (defined $self->worksheet) {
        $location .= ':' . $self->worksheet . ':' . ($self->cell // '');
    }
    elsif (defined $self->line) {
        $location .= ':' . $self->line;
        $location .= ':' . $self->column if defined $self->column;
    }
    my $line = "$location: " . $self->severity . ': ' . $self->message;
    # Names and values come from the file: none may start a new line or
    # send a terminal escape sequence.
    return $line =~ s/([\x00-\x1F\x7F-\x9F\x{2028}\x{2029}])/sprintf '\\u%04x', ord $1/ger;
}

# Column letters sort by length first, so Z comes before AA.
sub column_rank {
    my ($self) = @_;
    my $letters = $self->column // return 0;
    my $rank = 0;
    $rank = $rank * 26 + ord($_) - 64 for split //, $letters;
    return $rank;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Diagnostic - a located error or warning

=head1 SYNOPSIS

    print $_->as_string, "\n" for @$diagnostics;
    # products.jsonl:42:C: error: expected integer, found string

=head1 DESCRIPTION

One finding of validation, recalculation or conversion.

=head1 ATTRIBUTES

=over 4

=item file

Workbook file name (C<index.json> or a worksheet file) or, for conversion
losses, the source.

=item line

Line number. Optional.

=item column

Column letter. Optional.

=item worksheet

Worksheet name. Optional; set for conversion losses only.

=item cell

Location of a conversion loss within the worksheet: a cell address (C<D7>),
a column letter (C<D>), or the empty string for worksheet-wide losses. Set
for conversion losses only.

=item severity

C<error> or C<warning>.

=item message

Human-readable text. The text is not part of the format.

=back

=head1 METHODS

=head2 is_error

True if C<severity> is C<error>.

=head2 column_rank

Position of C<column> for sorting: C<A> is 1, C<Z> 26, C<AA> 27. Returns 0
without a column.

=head2 as_string

Returns C<FILE[:LINE[:COLUMN]]: SEVERITY: MESSAGE> as one line: control
characters, U+2028 and U+2029 in any part are written as C<\u> and four
hexadecimal digits, such as C<\u000a>. A conversion loss, which has a
C<worksheet>, is formatted as C<FILE:WORKSHEET:CELL: SEVERITY: MESSAGE>;
its severity is C<warning>, or C<error> in strict mode.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Validator>, L<Spreadsheet::JSSS::Converter>

=cut
