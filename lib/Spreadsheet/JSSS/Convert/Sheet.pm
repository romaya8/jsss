package Spreadsheet::JSSS::Convert::Sheet;

use Moose;
use Spreadsheet::JSSS::Diagnostic;

has name    => (is => 'ro', isa => 'Str', required => 1);
has file    => (is => 'ro', isa => 'Str', required => 1);
has cells   => (is => 'ro', isa => 'HashRef', default => sub { {} });
has losses  => (is => 'ro', isa => 'ArrayRef', default => sub { [] });
has rows    => (is => 'rw', isa => 'Int', default => 0);
has columns => (is => 'rw', isa => 'Int', default => 0);

# Column widths in the unit of spreadsheet files: [first, last, width]
# ranges in source order, and the default width of the worksheet.
has width_ranges  => (is => 'ro', isa => 'ArrayRef', default => sub { [] });
has default_width => (is => 'rw');

my %KINDS = map {$_ => 1} qw(string number boolean error date time datetime);

sub set {
    my ($self, $row, $column, %cell) = @_;
    die "unknown cell kind $cell{kind}\n" unless $KINDS{$cell{kind} // ''};
    die "invalid cell position $row,$column\n" unless $row =~ /\A[0-9]+\z/ && $column =~ /\A[0-9]+\z/;
    $self->cells->{"$row,$column"} = \%cell;
    $self->rows($row + 1)       if $row >= $self->rows;
    $self->columns($column + 1) if $column >= $self->columns;
    return;
}

sub add_widths {
    my ($self, $first, $last, $width) = @_;
    push @{$self->width_ranges}, [$first, $last, $width];
    return;
}

# The widths of the first $count columns. Each column is assigned once:
# $next[$i] skips to the next column without a width, so overlapping
# ranges cost no more than the columns they newly cover.
sub widths {
    my ($self, $count) = @_;
    my (@widths, @next);
    my $free = sub {
        my ($i) = @_;
        my $root = $i;
        $root = $next[$root] while defined $next[$root] && $root < $count;
        ($next[$i], $i) = ($root, $next[$i]) while defined $next[$i] && $next[$i] != $root;
        return $root;
    };
    for my $range (@{$self->width_ranges}) {
        my ($first, $last, $width) = @$range;
        $last = $count - 1 if $last >= $count;
        for (my $i = $free->($first); $i <= $last; $i = $free->($i)) {
            $widths[$i] = $width;
            $next[$i]   = $i + 1;
        }
    }
    return [map {$widths[$_] // $self->default_width} 0 .. $count - 1];
}

# Text of the source as messages show it: at most 100 characters.
sub short {
    my ($class, $text) = @_;
    return length $text > 100 ? substr($text, 0, 100) . "\x{2026}" : $text;
}

sub get {$_[0]->cells->{"$_[1],$_[2]"}}

sub loss {
    my ($self, $message, $where) = @_;
    push @{$self->losses}, Spreadsheet::JSSS::Diagnostic->new(
        file      => $self->file,
        worksheet => $self->name,
        cell      => $where // '',
        severity  => 'warning',
        message   => $message,
    );
    return;
}

sub letter {
    my ($class, $column) = @_;
    my $letters = '';
    for (my $n = $column + 1; $n > 0; $n = int(($n - 1) / 26)) {
        $letters = chr(65 + ($n - 1) % 26) . $letters;
    }
    return $letters;
}

sub column_number {
    my ($class, $letters) = @_;
    my $n = 0;
    $n = $n * 26 + ord($_) - 64 for split //, $letters;
    return $n - 1;
}

sub address {
    my ($class, $row, $column) = @_;
    return $class->letter($column) . ($row + 1);
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::Sheet - one worksheet between a spreadsheet file and JSSS

=head1 SYNOPSIS

    my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => 'Products', file => 'in.xlsx');
    $sheet->set(1, 1, kind => 'number', value => '19.99', decimals => 2, code => '0.00');
    $sheet->loss('comment not converted', 'B2');

=head1 DESCRIPTION

The format-neutral cell model of F<docs/jsss/conversion.md>. Readers fill it
from their file format; L<Spreadsheet::JSSS::Convert::Import> turns it into a
workbook. L<Spreadsheet::JSSS::Convert::Export> fills it from a workbook for
a writer. Rows and columns are 0-based; missing cells are empty.

A cell is a hash:

=over 4

=item kind

C<string>, C<number>, C<boolean>, C<error>, C<date>, C<time> or
C<datetime>.

=item value

Text in a fixed form: the string itself; a number as its shortest decimal
string (C<19.99>, C<1e+21>); a boolean as C<1> or C<0>; an error as shown
(C<#DIV/0!>); C<YYYY-MM-DD>, C<HH:MM:SS> or C<YYYY-MM-DDTHH:MM:SS>, seconds
with a fraction (C<.5>) only if the source has one.

=item decimals, percent, currency, symbol

Facts of the number format: the fixed number of decimals shown (absent for
a general format), whether it is a percent format, the ISO 4217 currency
code, and a currency symbol that has no unambiguous code.

=item code

The number format code in the Excel dialect, kept as C<display>.

=item formula

The formula in A1 notation without C<=>; C<value> is its cached result.

=back

=head1 METHODS

=head2 set, get

    $sheet->set($row, $column, %cell);
    my $cell = $sheet->get($row, $column);

=head2 rows, columns

One more than the largest row and column set.

=head2 add_widths, width_ranges, default_width, widths

    $sheet->add_widths($first, $last, $width);
    $sheet->default_width($width);
    my $widths = $sheet->widths($count);

Column widths in the unit of spreadsheet files, as readers find them:
ranges of 0-based columns in source order, and the worksheet default.
C<widths> returns the widths of the first C<$count> columns; the first
range that covers a column gives its width, the default the others, and
C<undef> where neither applies. Its time grows with the ranges and
C<$count>, not with the size of the ranges. C<width_ranges> returns the
ranges as C<[$first, $last, $width]>.

=head2 loss

    $sheet->loss($message, $where);

Records a warning L<Spreadsheet::JSSS::Diagnostic> for the sheet's file and
name; C<$where> is an A1 address, a column letter, or empty for the
worksheet.

=head2 letter, column_number, address

    Spreadsheet::JSSS::Convert::Sheet->letter(27);             # AB
    Spreadsheet::JSSS::Convert::Sheet->column_number('AB');    # 27
    Spreadsheet::JSSS::Convert::Sheet->address(1, 0);          # A2

Class methods for A1 notation of 0-based positions.

=head2 short

    Spreadsheet::JSSS::Convert::Sheet->short($text);

A formula or value as messages show it: the first 100 characters followed
by C<…> when it is longer, else unchanged.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format::Role::Reader>, F<docs/jsss/conversion.md>

=cut
