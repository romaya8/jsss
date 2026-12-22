package Spreadsheet::JSSS::Convert::Export;

use Moose;
use JSON::PP ();
use File::Find qw(find);
use Path::Tiny qw(path);
use Spreadsheet::JSSS::Convert::Decimal;
use Spreadsheet::JSSS::Convert::Formula;
use Spreadsheet::JSSS::Convert::Import;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::JSON;

has workbook => (is => 'ro', required => 1);
has file     => (is => 'ro', isa => 'Str', required => 1);
has sheets   => (is => 'ro', isa => 'ArrayRef', lazy => 1, builder => '_build_sheets');

has max_formula => (is => 'ro', isa => 'Maybe[Int]');

my $S = 'Spreadsheet::JSSS::Convert::Sheet';

# Column properties without a spreadsheet equivalent, in report order.
my @NOT_EXPORTED = qw(description pattern enum unique nullable minimum maximum unit);

my %DEFAULT_CODE = (date => 'yyyy-mm-dd', time => 'hh:mm:ss', timestamp => 'yyyy-mm-dd hh:mm:ss');

sub losses {[map {@{$_->losses}} @{$_[0]->sheets}]}

sub _build_sheets {
    my ($self) = @_;
    my $index   = $self->workbook->index;
    my @entries = @{$index->{worksheets} // []};
    my @sheets;
    for my $i (0 .. $#{$self->workbook->worksheets}) {
        my $sheet = $S->new(name => $self->workbook->worksheets->[$i]->name, file => $self->file);
        my @book = $i ? () : _properties($index, qw(format version worksheets));
        $sheet->loss('workbook ' . join(', ', @book) . ' not exported') if @book;
        my @lost = _properties($entries[$i] // {}, qw(name file));
        $sheet->loss('worksheet ' . join(', ', @lost) . ' not exported') if @lost;
        $sheet->loss("file $_ not exported") for $i ? () : $self->_other_files;
        push @sheets, $self->_sheet($self->workbook->worksheets->[$i], $sheet);
    }
    return \@sheets;
}

# Properties of an index object other than the given ones: the documented
# ones in specification order, then the others sorted.
sub _properties {
    my ($object, @exported) = @_;
    my %skip = map {$_ => 1} @exported;
    my @known = grep {exists $object->{$_}} qw(title description);
    my %known = map {$_ => 1} @known;
    return @known, sort grep {!$skip{$_} && !$known{$_}} keys %$object;
}

# Files of the workbook directory other than the index and worksheets.
sub _other_files {
    my ($self) = @_;
    my $index = $self->workbook->index;
    my $root  = path($self->workbook->path);
    my %listed = map {($_->{file} // '') => 1} @{$index->{worksheets} // []};
    $listed{'index.json'} = 1;
    my @files;
    find({no_chdir => 1, wanted => sub {push @files, path($File::Find::name)->relative($root)->stringify if -f}}, "$root");
    return sort grep {!$listed{$_}} @files;
}

# Whether a formula computes on or into a timestamp column: its cells hold
# days in the spreadsheet, seconds in JSSS.
sub _on_timestamps {
    my ($formula, $column, $types) = @_;
    return 1 if $column->type eq 'timestamp';
    my @names = $formula =~ /([A-Za-z_][A-Za-z0-9_]*)/g;
    return scalar grep {($types->{$_} // '') eq 'timestamp'} @names;
}

sub _text {
    my ($value) = @_;
    return ref $value eq 'Spreadsheet::JSSS::JSON::Number' ? $value->text : $value;
}

sub _sheet {
    my ($self, $worksheet, $sheet) = @_;
    my @columns = $worksheet->is_typed ? @{$worksheet->columns} : ();
    my %types   = map {$_->name => $_->type} @columns;
    my %letters  = map {$_->name => $_->letter} @columns;
    my %scales   = map {$_->name => $_->scale} @columns;
    my %integers = map {$_->name => 1} grep {$_->type eq 'integer'} @columns;
    # The names import derives from the headings: title, else name.
    my @derived = Spreadsheet::JSSS::Convert::Import->column_names(
        map {$_->definition->{title} // $_->name} @columns);
    for my $column (@columns) {
        my $definition = $column->definition;
        my @lost = $derived[$column->index] eq $column->name ? () : ('name');
        push @lost, grep {exists $definition->{$_}} @NOT_EXPORTED;
        push @lost, sort grep {/\Ax-/} keys %$definition;
        $sheet->loss('column ' . join(', ', @lost) . ' not exported', $column->letter) if @lost;
        $sheet->loss('time zone ' . $column->timezone . ' not stored', $column->letter) if $column->type eq 'timestamp';
        $sheet->add_widths($column->index, $column->index, $column->width) if defined $column->width;
    }
    # Column formulas not exported: on timestamps, or longer than the format
    # holds in the last row, where references are longest.
    my %dropped;
    for my $column (grep {$_->is_calculated} @columns) {
        my $a1 = Spreadsheet::JSSS::Convert::Formula->to_a1($column->formula, row => $worksheet->line_count,
            letters => \%letters, scales => \%scales, result_scale => $column->scale, integers => \%integers);
        next unless _on_timestamps($column->formula, $column, \%types) || $self->_too_long($a1);
        $dropped{$column->name} = 1;
        $sheet->loss('formula ' . $S->short($column->formula) . ' not exported, values kept', $column->letter);
    }
    my $row = 0;
    for my $line (1 .. $worksheet->line_count) {
        my $cells = $worksheet->cells($line);
        if (!@columns) {
            for my $i (0 .. $#$cells) {
                my $value = $cells->[$i];
                next unless defined $value;
                my %cell
                    = JSON::PP::is_bool($value) ? (kind => 'boolean', value => $value ? 1 : 0)
                    : ref $value                ? (kind => 'number',  value => _text($value))
                    :                             (kind => 'string',  value => $value);
                $sheet->set($row, $i, %cell);
            }
        }
        elsif ($worksheet->is_header_row($line)) {
            my $definition = $line == $worksheet->definition_line;
            for my $i (0 .. $#$cells) {
                my $cell  = $cells->[$i];
                my $title = $definition ? $cell->{title} // $cell->{name} : ref $cell eq 'HASH' ? $cell->{title} : undef;
                $sheet->set($row, $i, kind => 'string', value => $title) if defined $title && length $title;
            }
        }
        else {
            for my $column (@columns) {
                my $value = $cells->[$column->index];
                my ($formula, $override);
                if (ref $value eq 'HASH') {
                    ($formula, $value, $override) = ($value->{formula}, $value->{value}, 1);
                }
                elsif ($column->is_calculated && !$dropped{$column->name}) {
                    $formula = $column->formula;
                }
                next unless defined $value;
                my %cell = $self->_value($column, $value);
                if (defined $formula) {
                    my $a1 = Spreadsheet::JSSS::Convert::Formula->to_a1($formula,
                        row => $row + 1, letters => \%letters, scales => \%scales, result_scale => $column->scale,
                        integers => \%integers);
                    if ($override && (_on_timestamps($formula, $column, \%types) || $self->_too_long($a1))) {
                        $sheet->loss('formula ' . $S->short($formula) . ' not exported, value kept',
                            $S->address($row, $column->index));
                    }
                    else {
                        $cell{formula} = $a1;
                    }
                }
                $sheet->set($row, $column->index, %cell);
            }
        }
        $row++;
    }
    return $sheet;
}

sub _too_long {
    my ($self, $a1) = @_;
    return defined $self->max_formula && length $a1 > $self->max_formula;
}

sub _value {
    my ($self, $column, $value) = @_;
    my $type = $column->type;
    my $code = $column->display;
    my %cell;
    if ($type eq 'integer') {
        my $n = length($column->scale) - 1;
        %cell = (kind => 'number', value => Spreadsheet::JSSS::Convert::Decimal->divide(_text($value), $n));
        $code //= '0.' . '0' x $n if $n > 0;
    }
    elsif ($type eq 'number') {
        %cell = (kind => 'number', value => Spreadsheet::JSSS::JSON::format_number($value->value));
    }
    elsif ($type eq 'boolean') {
        %cell = (kind => 'boolean', value => $value ? 1 : 0);
    }
    elsif ($type eq 'timestamp') {
        %cell = (kind => 'datetime', value => _local_time(_text($value), $column->timezone));
    }
    elsif ($type eq 'date' || $type eq 'time') {
        %cell = (kind => $type, value => $value);
    }
    else {
        %cell = (kind => 'string', value => $value);
    }
    $code //= $DEFAULT_CODE{$type};
    $cell{code} = $code if defined $code;
    return %cell;
}

# YYYY-MM-DDTHH:MM:SS of a timestamp in an IANA time zone.
sub _local_time {
    my ($seconds, $zone) = @_;
    if ($zone eq 'UTC') {
        my @t = gmtime $seconds;
        return sprintf '%04d-%02d-%02dT%02d:%02d:%02d', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1, 0];
    }
    require DateTime;
    return DateTime->from_epoch(epoch => $seconds, time_zone => $zone)->strftime('%Y-%m-%dT%H:%M:%S');
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::Export - spreadsheet sheets from a JSSS workbook

=head1 SYNOPSIS

    my $export = Spreadsheet::JSSS::Convert::Export->new(
        workbook => Spreadsheet::JSSS->open('inventory.jsss'),
        file     => 'inventory.jsss',
    );
    $writer->write_sheets($export->sheets, 'inventory.xlsx');
    print $_->as_string, "\n" for @{$export->losses};

=head1 DESCRIPTION

Implements "Export" of F<docs/jsss/conversion.md>: one
L<Spreadsheet::JSSS::Convert::Sheet> per worksheet, header rows as text,
scaled integers as exact human values, dates and times as date cells,
column formulas and overrides as A1 formulas with their stored results as
cached values. C<display> becomes the number format code; scaled columns
without one get C<0.00>-style codes and date columns ISO-style codes.

The workbook must be valid; the converter validates it first.

=head1 ATTRIBUTES

=over 4

=item workbook

An opened L<Spreadsheet::JSSS::Workbook>.

=item file

The source named in loss diagnostics.

=item sheets

The resulting sheets, in index order.

=item max_formula

The longest formula, in characters of its A1 text, that the target format
holds; undefined means no limit. A longer column formula is written as
values, with one loss for the column; it is measured in the last row, where
its references are longest. A longer formula override is written as its
value, with one loss for the cell.

=back

=head1 METHODS

=head2 losses

The losses of all sheets: workbook, worksheet and column properties and
files not exported, time zones not stored, and formulas written as values.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Convert::Import>, F<docs/jsss/conversion.md>

=cut
