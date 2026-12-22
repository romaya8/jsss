package Spreadsheet::JSSS::Format;

use Moose;
use File::Basename qw(dirname);
use Cwd ();
use Spreadsheet::JSSS::Convert::NumberFormat;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::Diagnostic;

# Formats are the modules next to this file; an installed copy elsewhere in
# @INC must not bring back a format that was removed here.
use Module::Pluggable
    search_path        => ['Spreadsheet::JSSS::Format'],
    search_dirs        => [Cwd::abs_path(dirname(__FILE__) . '/../..')],
    search_dirs_strict => 1,
    except             => qr/::Role::/,
    sub_name           => '_plugins',
    require            => 1,
    inner              => 0;

has path => (is => 'ro', isa => 'Str', required => 1);

# Resource limits of docs/jsss/conversion.md; tests lower them.
has max_entries     => (is => 'ro', isa => 'Int', default => 10_000);
has max_entry_bytes => (is => 'ro', isa => 'Int', default => 256 * 1024**2);
has max_total_bytes => (is => 'ro', isa => 'Int', default => 1024**3);
has max_file_bytes  => (is => 'ro', isa => 'Int', default => 64 * 1024**2);
has max_cells       => (is => 'ro', isa => 'Int', default => 1_000_000);
has max_rows        => (is => 'ro', isa => 'Int', default => 1_048_576);
has max_columns     => (is => 'ro', isa => 'Int', default => 16_384);
has max_text        => (is => 'ro', isa => 'Int', default => 256 * 1024**2);
has max_formula     => (is => 'ro', isa => 'Int', default => 8192);
has max_zip_bytes   => (is => 'ro', isa => 'Int', default => 1024**3);
has max_dom_bytes   => (is => 'ro', isa => 'Int', default => 32 * 1024**2);
has max_worksheets  => (is => 'ro', isa => 'Int', default => 10_000);
has max_nodes       => (is => 'ro', isa => 'Int', default => 1_000_000);
has max_name        => (is => 'ro', isa => 'Int', default => 255);
has max_format      => (is => 'ro', isa => 'Int', default => 1024);
has max_depth       => (is => 'ro', isa => 'Int', default => 32);
has max_styles      => (is => 'ro', isa => 'Int', default => 65_536);
has max_grid        => (is => 'ro', isa => 'Int', default => 10_000_000);

# Characters of cell text and formulas, and cells and cell losses, read so
# far, all worksheets together.
has _text_count => (is => 'rw', isa => 'Int', default => 0);
has _cell_count => (is => 'rw', isa => 'Int', default => 0);

# Facts of Convert::NumberFormat by number format.
has _facts => (is => 'ro', default => sub { {} });

my @FORMATS;

sub formats {
    my ($class) = @_;
    @FORMATS = sort {length $b->suffix <=> length $a->suffix || $a->suffix cmp $b->suffix} __PACKAGE__->_plugins
        unless @FORMATS;
    return @FORMATS;
}

sub class_for {
    my ($class, $path) = @_;
    my ($format) = grep {$path =~ /\Q${\$_->suffix}\E\z/i} $class->formats;
    return $format;
}

sub suffix      {die ref($_[0]) || $_[0], " has no suffix\n"}
sub description {die ref($_[0]) || $_[0], " has no description\n"}

sub is_workbook {$_[0]->does('Spreadsheet::JSSS::Format::Role::Workbook')}
sub can_read    {$_[0]->does('Spreadsheet::JSSS::Format::Role::Reader') || $_[0]->is_workbook}
sub can_write   {$_[0]->does('Spreadsheet::JSSS::Format::Role::Writer') || $_[0]->is_workbook}

# Counts cells, or cell losses, against max_cells, before they are expanded
# or stored.
sub count_cells {
    my ($self, $cells) = @_;
    $self->fail('more than ' . $self->max_cells . ' cells') if $self->_cell_count + $cells > $self->max_cells;
    $self->_cell_count($self->_cell_count + $cells);
    return;
}

# Counts characters of cell text and formulas against max_text; a reader
# calls it once per cell a text or formula stands for, before expanding it.
sub count_text {
    my ($self, $characters) = @_;
    $self->check_text($characters);
    $self->_text_count($self->_text_count + $characters);
    return;
}

# Fails if that many more characters would exceed max_text, without
# counting them.
sub check_text {
    my ($self, $characters) = @_;
    $self->fail('more than ' . $self->max_text . ' characters of text and formulas')
        if $self->_text_count + $characters > $self->max_text;
    return;
}

# The number an XML attribute or element holds, or undef. A digit run
# matches in one way only, so a failing match takes linear time.
sub number {
    my ($class, $text) = @_;
    my ($number) = $text =~ /\A\s*(-?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?)\s*\z/ or return undef;
    return $class->is_finite($number) ? 0 + $number : undef;
}

# A number cell value must be finite: JSON has no infinity or NaN.
sub is_finite {
    my ($class, $number) = @_;
    return $number == $number && $number - $number == 0;
}

sub check_formula {
    my ($self, $formula, $where) = @_;
    $self->fail('formula longer than ' . $self->max_formula . " characters in cell $where")
        if length $formula > $self->max_formula;
    return;
}

# A worksheet name is repeated in every loss report of the worksheet.
sub check_name {
    my ($self, $name) = @_;
    $self->fail('worksheet name longer than ' . $self->max_name . ' characters') if length $name > $self->max_name;
    return;
}

sub check_format {
    my ($self, $code) = @_;
    $self->fail('number format longer than ' . $self->max_format . ' characters') if length $code > $self->max_format;
    return;
}

sub format_facts {
    my ($self, $code) = @_;
    return $self->_facts->{$code // ''} //= Spreadsheet::JSSS::Convert::NumberFormat->analyze($code);
}

sub check_date_time {
    my ($self, $text, $where, $date, $time) = @_;
    my $valid = 1;
    if (defined $date) {
        my ($y, $m, $d) = split /-/, $date;
        my $leap = $y % 4 == 0 && ($y % 100 != 0 || $y % 400 == 0);
        $valid = $y >= 1 && $m >= 1 && $m <= 12 && $d >= 1
            && $d <= (31, $leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)[$m - 1];
    }
    if (defined $time) {
        my ($h, $mi, $s) = split /:/, $time;
        $valid &&= $h <= 23 && $mi <= 59 && $s < 60;
    }
    $self->fail('invalid date ' . Spreadsheet::JSSS::Convert::Sheet->short($text) . " in cell $where") unless $valid;
    return;
}

# Worksheet names the imported workbook can hold: not empty, not repeated.
sub check_names {
    my ($self, $sheets) = @_;
    my %seen;
    for my $name (map {$_->name} @$sheets) {
        $self->fail('worksheet without a name') if $name eq '';
        $self->fail("duplicate worksheet name $name") if $seen{$name}++;
    }
    return;
}

# The import builds every row of a worksheet up to its last column, however
# few cells it holds.
sub check_grid {
    my ($self, $sheets) = @_;
    my $cells = 0;
    $cells += $_->rows * $_->columns for @$sheets;
    $self->fail('worksheets larger than ' . $self->max_grid . ' cells, empty ones included') if $cells > $self->max_grid;
    return;
}

sub check_worksheets {
    my ($self, $count) = @_;
    $self->fail('more than ' . $self->max_worksheets . ' worksheets') if $count > $self->max_worksheets;
    return;
}

# Dies with an error diagnostic about the source; the converter reports it.
sub fail {
    my ($self, $message, %where) = @_;
    die Spreadsheet::JSSS::Diagnostic->new(file => $self->path, severity => 'error', message => $message, %where);
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format - base class of the conversion formats

=head1 SYNOPSIS

    my $class  = Spreadsheet::JSSS::Format->class_for('inventory.xlsx');
    my $format = $class->new(path => 'inventory.xlsx');
    my $sheets = $format->read_sheets if $format->can_read;

=head1 DESCRIPTION

Each file format of C<jsss convert> is one subclass in the
C<Spreadsheet::JSSS::Format::> name space, which extends this class and
composes roles for what it can do:

=over 4

=item L<Spreadsheet::JSSS::Format::Role::Workbook>

The JSSS side: a workbook directory or archive.

=item L<Spreadsheet::JSSS::Format::Role::Reader>

A spreadsheet format that can be imported.

=item L<Spreadsheet::JSSS::Format::Role::Writer>

A spreadsheet format that can be exported.

=item L<Spreadsheet::JSSS::Format::Role::Package>

Bounded reading of ZIP containers and their XML parts.

=back

The formats are found at run time among the modules next to this file, not
elsewhere in C<@INC>. Deleting a format's module removes the format; nothing
else lists them.

=head1 CLASS METHODS

=head2 formats

    my @classes = Spreadsheet::JSSS::Format->formats;

All format classes, longest suffix first, so C<.jsss.zip> is matched before
C<.zip> would be.

=head2 class_for

    my $class = Spreadsheet::JSSS::Format->class_for($path);

The format class whose suffix ends C<$path>, case-insensitively, or
C<undef>.

=head2 suffix, description

The file name suffix, such as C<.xlsx>, and a short name of the format.
Every format class overrides both.

=head1 ATTRIBUTES

=over 4

=item path

The file or directory, as a character string.

=item max_entries, max_entry_bytes, max_total_bytes, max_dom_bytes, max_file_bytes, max_zip_bytes, max_cells, max_rows, max_columns, max_text, max_formula, max_worksheets, max_nodes, max_name, max_format, max_depth, max_styles, max_grid

The resource limits of F<docs/jsss/conversion.md>: ZIP entries, inflated bytes
of one entry, of all entries and of an XML part read as a whole, size of a
binary spreadsheet file and of a ZIP container, non-empty cells and cell
losses of a spreadsheet, rows and columns per worksheet, characters of cell
text and formulas of a spreadsheet, characters of one formula, worksheets
of a spreadsheet, XML nodes of a part, element or row read as a whole,
characters of a worksheet name and of a number format, names in the path of
an archive entry, fonts or cell formats of an XLS file, and cells of all
worksheets with the empty ones.

=back

=head1 METHODS

=head2 is_workbook, can_read, can_write

Whether the format is the JSSS side, can be a conversion source, or can be a
conversion target.

=head2 fail

    $format->fail($message, worksheet => $name, cell => 'B2');

Dies with an error L<Spreadsheet::JSSS::Diagnostic> for the format's path.
The converter reports it and writes nothing.

=head2 count_text, check_text

    $format->count_text($characters);

Counts characters of cell text and formulas against C<max_text> and fails
beyond it. A reader calls it once per cell a text or formula stands for,
before expanding a repeat, a shared string or a shared formula.
C<check_text> fails if that many more characters would exceed the limit,
without counting them.

=head2 count_cells

    $format->count_cells($cells);

Counts non-empty cells and cell losses (comments, merged ranges, formulas
without cached value) against C<max_cells>, all worksheets together, and
fails beyond it. A reader calls it before it expands a repeat or stores a
cell or loss.

=head2 check_names

    $format->check_names($sheets);

Fails if a worksheet of the read sheets has an empty name or the name of
an earlier one; the converter calls it after C<read_sheets>.

=head2 check_grid

    $format->check_grid($sheets);

Fails if rows times columns, summed over the read sheets, exceed
C<max_grid>; the converter calls it after C<read_sheets>.

=head2 check_worksheets

    $format->check_worksheets($count);

Fails if a spreadsheet has more than C<max_worksheets> worksheets. A reader
calls it before it reads the worksheets, or, when it streams them, before
each one.

=head2 check_formula

    $format->check_formula($formula, $cell);

Fails if the formula is longer than C<max_formula> characters.

=head2 check_name, check_format

    $format->check_name($name);
    $format->check_format($code);

Fail if a worksheet name is longer than C<max_name> characters or a number
format longer than C<max_format>.

=head2 format_facts

    my $facts = $format->format_facts($code);

What L<Spreadsheet::JSSS::Convert::NumberFormat/analyze> returns for a number
format, analysed once per format object. Callers must not change it.

=head2 check_date_time

    $format->check_date_time($text, $cell, $date, $time);

Fails with C<invalid date TEXT in cell CELL> unless the date part
C<YYYY-MM-DD> is a day of the proleptic Gregorian calendar and the time
part C<hh:mm:ss>, with optional fraction, is a time of day. Either part
may be undefined. The reader checks the syntax of C<$text> itself.

=head2 number

    my $number = Spreadsheet::JSSS::Format->number($text);

The finite number that C<$text> holds in XML decimal notation, with
optional exponent and surrounding white space, or C<undef>.

=head2 is_finite

    Spreadsheet::JSSS::Format->is_finite($number);

Whether a number is finite: JSON has no infinity or NaN, so a reader
rejects such a cell value as invalid.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Converter>, F<docs/jsss/conversion.md>

=cut
