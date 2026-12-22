package Spreadsheet::JSSS::Convert::Import;

use Moose;
use utf8;
use Encode qw(encode);
use JSON::PP ();
use Spreadsheet::JSSS::Convert::Decimal;
use Spreadsheet::JSSS::Convert::Formula;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::Diagnostic;
use Spreadsheet::JSSS::Formula;
use Spreadsheet::JSSS::JSON;

has sheets => (is => 'ro', isa => 'ArrayRef', required => 1);
has file   => (is => 'ro', isa => 'Str', required => 1);
has losses => (is => 'ro', isa => 'ArrayRef', default => sub { [] });

my $D = 'Spreadsheet::JSSS::Convert::Decimal';
my $S = 'Spreadsheet::JSSS::Convert::Sheet';

sub write {
    my ($self, $dir) = @_;
    mkdir encode('UTF-8', $dir) or die "cannot create $dir: $!\n";
    my (@entries, %files, %next);
    for my $sheet (@{$self->sheets}) {
        $self->_check_characters(undef, $sheet->name);
        my $base = substr(lc($sheet->name) =~ s/[^a-z0-9]+/_/gr =~ s/\A_+//r, 0, 64) =~ s/_+\z//r;
        $base = 'sheet' unless length $base;
        my $file = "$base.jsonl";
        # Numbers continue where the last duplicate of the base stopped.
        for (my $i = $next{$base} // 2; $files{$file}; $i++) {
            $file = "${base}_$i.jsonl";
            $next{$base} = $i + 1;
        }
        $files{$file} = 1;
        my $lines = $self->_worksheet($sheet);
        my @json = map {Spreadsheet::JSSS::JSON->encode_canonical($_) . "\n"} @$lines;
        $self->_check_characters($sheet, @json);
        _spew("$dir/$file", join '', @json);
        push @entries, {name => $sheet->name, file => $file};
    }
    my $index = {format => 'JSSS', version => '0.2', worksheets => \@entries};
    _spew("$dir/index.json", Spreadsheet::JSSS::JSON->encode_canonical($index) . "\n");
    return;
}

# Encoding would silently replace characters JSSS does not allow. The lines
# of a worksheet are its rows; without a worksheet, the text is its name.
sub _check_characters {
    my ($self, $sheet, @lines) = @_;
    for my $i (0 .. $#lines) {
        next unless $lines[$i] =~ /([\p{Noncharacter_Code_Point}\p{Surrogate}])/;
        die Spreadsheet::JSSS::Diagnostic->new(
            file     => $self->file,
            severity => 'error',
            message  => sprintf('invalid character U+%04X in ', ord $1) . ($sheet ? 'row ' . ($i + 1) : 'a worksheet name'),
            ($sheet ? (worksheet => $sheet->name) : ()),
        );
    }
    return;
}

sub _spew {
    my ($path, $text) = @_;
    open my $fh, '>:raw', encode('UTF-8', $path) or die "cannot write $path: $!\n";
    print {$fh} encode('UTF-8', $text) or die "cannot write $path: $!\n";
    close $fh or die "cannot write $path: $!\n";
    return;
}

# Returns the lines of one worksheet as Perl rows; records its losses.
sub _worksheet {
    my ($self, $sheet) = @_;
    my $state = {sheet => $sheet, losses => []};
    my ($rows, $columns) = ($sheet->rows, $sheet->columns);
    my @lines;
    my $typed = $rows > 0 && $self->_is_header($sheet);
    my @defs;
    if ($typed) {
        @defs = map {$self->_column($state, $_)} 0 .. $columns - 1;
        for my $def (@defs) {
            my $cell = $sheet->get(0, $def->{index});
            $def->{title} = $cell ? $cell->{value} : '';
        }
        if (my @conflicts = grep {$_->{conflict}} @defs) {
            $state->{losses} = [];    # the headerless pass reports cells again
            $self->_loss($state, $_->{index}, -1, "types $_->{conflict} conflict, worksheet imported headerless")
                for @conflicts;
            $typed = 0;
        }
    }
    if ($typed) {
        $self->_names(\@defs);
        $self->_formulas($state, \@defs);
        $self->_widths($state, \@defs);
        for my $def (grep {$_->{no_scale} && $_->{type} eq 'number'} @defs) {
            $self->_loss($state, $def->{index}, -1, 'no fixed scale fits, imported as number');
        }
        my @definition;
        for my $def (@defs) {
            my %column = (name => $def->{name}, title => $def->{title}, type => $def->{type});
            $column{scale}    = Spreadsheet::JSSS::JSON::Number->new($def->{scale}) if $def->{scale} && $def->{scale} ne '1';
            $column{unit}     = $def->{unit}    if defined $def->{unit};
            $column{display}  = $def->{display} if defined $def->{display};
            $column{timezone} = 'UTC'           if $def->{type} eq 'timestamp';
            $column{formula}  = $def->{formula} if defined $def->{formula};
            $column{width}    = $def->{width}   if defined $def->{width};
            push @definition, \%column;
        }
        $definition[0]{heading} = Spreadsheet::JSSS::JSON::Number->new(1) if @definition;
        push @lines, \@definition;
        for my $row (1 .. $rows - 1) {
            push @lines, [map {$_->{cells}[$row]} @defs];
        }
    }
    else {
        for my $row (0 .. $rows - 1) {
            push @lines, [map {$self->_plain($state, $row, $_)} 0 .. $columns - 1];
        }
    }
    my @sorted = sort {$a->[0] <=> $b->[0] || $a->[1] <=> $b->[1]} @{$state->{losses}};
    push @{$self->losses}, map {$_->[2]} @sorted;
    return \@lines;
}

# A loss at a cell, at a column ($row -1) or of the worksheet (both -1).
sub _loss {
    my ($self, $state, $column, $row, $message) = @_;
    my $where = $column < 0 ? '' : $row < 0 ? $S->letter($column) : $S->address($row, $column);
    push @{$state->{losses}}, [$column, $row, Spreadsheet::JSSS::Diagnostic->new(
        file      => $self->file,
        worksheet => $state->{sheet}->name,
        cell      => $where,
        severity  => 'warning',
        message   => $message,
    )];
    return;
}

# Whether the first row is a column definition row: distinct texts and
# empty cells, no empty cell after the last text, and at least two texts
# unless the worksheet has one column; a title cell alone is not a header.
sub _is_header {
    my ($self, $sheet) = @_;
    my %seen;
    my $gap;    # an empty cell since the last text cell
    for my $column (0 .. $sheet->columns - 1) {
        my $cell = $sheet->get(0, $column);
        if (!$cell || !length $cell->{value}) {
            return 0 if $cell && ($cell->{kind} ne 'string' || defined $cell->{formula});
            $gap = 1;
            next;
        }
        return 0 unless $cell->{kind} eq 'string' && !defined $cell->{formula};
        return 0 if $seen{$cell->{value}}++;
        $gap = 0;
    }
    return keys %seen >= ($sheet->columns > 1 ? 2 : 1) && !$gap;
}

# A headerless cell: the plain JSON value.
sub _plain {
    my ($self, $state, $row, $column) = @_;
    my $cell = $state->{sheet}->get($row, $column) or return undef;
    $self->_loss($state, $column, $row, 'formula ' . $S->short($cell->{formula}) . ' not supported, value kept')
        if defined $cell->{formula};
    my $kind = $cell->{kind};
    if ($kind eq 'error') {
        $self->_loss($state, $column, $row, 'error value ' . $S->short($cell->{value}) . ' imported as null');
        return undef;
    }
    return Spreadsheet::JSSS::JSON::Number->new($cell->{value}) if $kind eq 'number';
    return $cell->{value} ? JSON::PP::true : JSON::PP::false if $kind eq 'boolean';
    return $cell->{value};
}

# Infers the type of one column from its data cells and computes the stored
# values; returns {conflict => 'A and B'} if the cells disagree.
sub _column {
    my ($self, $state, $index) = @_;
    my $sheet = $state->{sheet};
    my $def   = {index => $index, cells => [], numeric => [], formulas => {}};
    my (@kinds, %kinds, @cells);
    for my $row (1 .. $sheet->rows - 1) {
        my $cell = $sheet->get($row, $index) or next;
        $def->{formulas}{$row} = $cell->{formula} if defined $cell->{formula};
        if ($cell->{kind} eq 'error') {
            $self->_loss($state, $index, $row, 'error value ' . $S->short($cell->{value}) . ' imported as null');
            next;
        }
        push @kinds, $cell->{kind} unless $kinds{$cell->{kind}}++;
        push @cells, [$row, $cell];
    }
    if (@kinds > 1) {
        $def->{conflict} = "$kinds[0] and $kinds[1]";
        return $def;
    }
    my $kind = $kinds[0] // 'string';
    my ($first) = map {$_->[1]} @cells;
    $def->{display} = $first->{code} if $first && defined $first->{code} && $first->{code} ne 'General';
    if ($kind eq 'number') {
        $self->_numeric($state, $def, \@cells);
    }
    elsif ($kind eq 'boolean') {
        $def->{type} = 'boolean';
        $def->{cells}[$_->[0]] = $_->[1]{value} ? JSON::PP::true : JSON::PP::false for @cells;
    }
    elsif ($kind eq 'string') {
        $def->{type} = 'string';
        $def->{cells}[$_->[0]] = $_->[1]{value} for @cells;
    }
    elsif (grep {$_->[1]{value} =~ /\./} @cells) {
        $def->{type} = 'string';
        $def->{cells}[$_->[0]] = $_->[1]{value} for @cells;
        $self->_loss($state, $index, -1, 'fractional seconds, imported as string');
    }
    elsif ($kind eq 'datetime') {
        $def->{type} = 'timestamp';
        for my $item (@cells) {
            my $seconds = _epoch($item->[1]{value});
            $def->{cells}[$item->[0]]   = Spreadsheet::JSSS::JSON::Number->new($seconds);
            $def->{numeric}[$item->[0]] = $seconds;
        }
    }
    else {
        $def->{type} = $kind;
        $def->{cells}[$_->[0]] = $_->[1]{value} for @cells;
    }
    return $def;
}

sub _numeric {
    my ($self, $state, $def, $cells) = @_;
    my @values = map {$_->[1]{value}} @$cells;
    if (grep {!$D->is_integer($_)} @values and !grep {!$D->is_whole($_)} @values) {
        $def->{type} = 'string';
        delete $def->{display};
        $def->{cells}[$_->[0]] = $_->[1]{value} for @$cells;
        $self->_loss($state, $def->{index}, -1, 'integer outside ±(2^53−1), imported as string');
        return;
    }
    my %facts = map {my $c = $_->[1]; (($c->{percent} ? 'p' : '') . ($c->{decimals} // 'g') => 1)} @$cells;
    my @facts = keys %facts;
    my ($percent, $n);
    if (@facts == 1 && $facts[0] =~ /\A(p?)([0-9]+)\z/) {
        ($percent, $n) = ($1 ? 1 : 0, $2);
    }
    elsif (@facts <= 1 && !grep {!$D->is_integer($_)} @values) {
        ($percent, $n) = (0, 0);
    }
    my $shift = defined $n ? $n + ($percent ? 2 : 0) : undef;
    my @stored;
    if (defined $shift && $shift <= 15) {
        @stored = map {$D->shift_to_integer($_, $shift)} @values;
        if (grep {!defined} @stored) {
            # A column formula may still round to this scale; see _formulas.
            @{$def}{qw(round_shift round_decimals)} = ($shift, $n);
            undef $shift;
        }
    }
    else {
        undef $shift;
    }
    unless (defined $shift) {
        $def->{type} = 'number';
        for my $item (@$cells) {
            $def->{cells}[$item->[0]]   = Spreadsheet::JSSS::JSON::Number->new($item->[1]{value});
            $def->{numeric}[$item->[0]] = 0 + $item->[1]{value};
        }
        $def->{no_scale} = 1;    # reported unless a column formula rounds to a scale
    }
    else {
        $def->{type}  = 'integer';
        $def->{scale} = '1' . '0' x $shift;
        for my $i (0 .. $#$cells) {
            $def->{cells}[$cells->[$i][0]]   = Spreadsheet::JSSS::JSON::Number->new($stored[$i]);
            $def->{numeric}[$cells->[$i][0]] = 0 + $stored[$i];
        }
    }
    return if $percent;
    my ($currency) = grep {defined} map {$_->[1]{currency}} @$cells;
    my ($symbol)   = grep {defined} map {$_->[1]{symbol}} @$cells;
    if (defined $currency) {
        $def->{unit} = $currency;
    }
    elsif (defined $symbol) {
        $self->_loss($state, $def->{index}, -1, "currency $symbol not recognized, no unit set");
    }
    return;
}

# Seconds since the epoch of YYYY-MM-DDTHH:MM:SS read as UTC.
sub _epoch {
    my ($text) = @_;
    my ($y, $m, $d, $hh, $mm, $ss) = $text =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})\z/
        or die "bad date-time $text\n";
    # Days from civil (H. Hinnant), exact for the proleptic Gregorian calendar.
    $y -= $m <= 2;
    my $era = int(($y >= 0 ? $y : $y - 399) / 400);
    my $yoe = $y - $era * 400;
    my $doy = int((153 * ($m + ($m > 2 ? -3 : 9)) + 2) / 5) + $d - 1;
    my $doe = $yoe * 365 + int($yoe / 4) - int($yoe / 100) + $doy;
    my $days = $era * 146097 + $doe - 719468;
    return $days * 86400 + $hh * 3600 + $mm * 60 + $ss;
}

sub _names {
    my ($self, $defs) = @_;
    my @names = $self->column_names(map {$_->{title}} @$defs);
    $_->{name} = shift @names for @$defs;
    return;
}

sub column_names {
    my ($class, @titles) = @_;
    my (%used, %next, @names);
    no warnings 'surrogate';    # write reports them
    for my $title (@titles) {
        my $base = lc($title) =~ s/[^a-z0-9]+/_/gr;
        $base = 'column_' . lc $S->letter($#names + 1) unless length $title;
        $base = "_$base" if $base =~ /\A[0-9]/;
        $base = 'column' if $base eq '';
        my $name = $base;
        # As for the file names in write.
        for (my $i = $next{$base} // 2; $used{$name}; $i++) {
            $name = "${base}_$i";
            $next{$base} = $i + 1;
        }
        $used{$name} = 1;
        push @names, $name;
    }
    return @names;
}

# Column widths rounded to one decimal, as in docs/jsss/conversion.md
# "Column Widths".
sub _widths {
    my ($self, $state, $defs) = @_;
    my $widths = $state->{sheet}->widths(scalar @$defs);
    for my $def (@$defs) {
        my $width  = $widths->[$def->{index}] // next;
        my $tenths = $D->round_to_integer(Spreadsheet::JSSS::JSON::format_number($width), 1);
        if (defined $tenths && $tenths > 0 && $tenths <= 2550) {
            $def->{width} = Spreadsheet::JSSS::JSON::Number->new($D->divide($tenths, 1));
        }
        else {
            $self->_loss($state, $def->{index}, -1, 'column width not converted');
        }
    }
    return;
}

# Column formulas and overrides, as in docs/jsss/conversion.md "Formulas".
sub _formulas {
    my ($self, $state, $defs) = @_;
    my $sheet  = $state->{sheet};
    my %names  = map {$_->{index} => $_->{name}} @$defs;
    my %scales = map {$_->{index} => $_->{scale} // 1} grep {$_->{type} =~ /\A(?:integer|number|timestamp)\z/} @$defs;
    # Columns whose results only fit the scale of their number format are
    # rounded before any formula is translated, so that formulas referring
    # to them see the final scales. A column referring to another such
    # column is not rounded: its cached results come from unrounded values.
    my %candidates = map {$_->{index} => 1} grep {defined $_->{round_shift} && %{$_->{formulas}}} @$defs;
    my %rounded;
    for my $index (sort {$a <=> $b} keys %candidates) {
        my $def = $defs->[$index];
        next if grep {$candidates{$_}} _references($def);
        my $copy = _rounded($def) // next;
        my @trial = @$defs;
        $trial[$index] = $copy;
        my $plan = $self->_plan($sheet, $copy, \@trial, \%names, {%scales, $index => $copy->{scale}});
        $rounded{$index} = $copy if defined $plan->{formula} && !%{$plan->{overrides}} && !@{$plan->{lost}};
    }
    for my $index (keys %rounded) {
        $defs->[$index] = $rounded{$index};
        $scales{$index} = $rounded{$index}{scale};
    }
    for my $def (@$defs) {
        next unless %{$def->{formulas}};
        my $index = $def->{index};
        my $plan  = $self->_plan($sheet, $def, $defs, \%names, \%scales);
        if ($rounded{$index}) {
            $self->_loss($state, $index, -1,
                'formula ' . $S->short($plan->{source}) . " rounded to $def->{round_decimals} decimals");
        }
        if (defined $plan->{mismatch}) {
            $self->_loss($state, $index, -1,
                'formula ' . $S->short($plan->{mismatch}) . ' does not reproduce the cached values, values kept');
        }
        $def->{formula} = $plan->{formula} if defined $plan->{formula};
        if (@{$plan->{filled}}) {
            undef $def->{cells}[$_], undef $def->{numeric}[$_] for @{$plan->{filled}};
            $self->_loss($state, $index, -1, 'formula ' . $S->short($plan->{source}) . ' on empty rows, imported as empty');
        }
        for my $row (sort {$a <=> $b} keys %{$plan->{overrides}}) {
            $def->{cells}[$row] = {formula => $plan->{overrides}{$row}, value => $def->{cells}[$row]};
            $self->_loss($state, $index, $row, 'formula ' . $S->short($def->{formulas}{$row}) . ' kept as override');
        }
        for my $row (@{$plan->{lost}}) {
            $self->_loss($state, $index, $row, 'formula ' . $S->short($def->{formulas}{$row}) . ' not supported, value kept');
        }
    }
    return;
}

# The columns that the translatable formulas of a column refer to.
sub _references {
    my ($def) = @_;
    my %columns;
    for my $row (keys %{$def->{formulas}}) {
        my $parsed = Spreadsheet::JSSS::Convert::Formula->parse_a1($def->{formulas}{$row}, $row + 1) or next;
        $columns{$_} = 1 for $parsed->columns;
    }
    return keys %columns;
}

# How the formulas of one column translate: the column formula or undef,
# overrides by row, rows whose formula is lost, and the source text of the
# column formula, or of the most common formula that does not reproduce
# the cached values (mismatch), and rows filled with the column formula
# where it gives 0 from empty operands (filled).
sub _plan {
    my ($self, $sheet, $def, $defs, $names, $scales) = @_;
    my $formulas = $def->{formulas};
    my $index    = $def->{index};
    my %jsss;    # row => [key, JSSS formula, operand columns], for translatable cells
    if ($def->{type} eq 'integer') {
        for my $row (keys %$formulas) {
            my $parsed = Spreadsheet::JSSS::Convert::Formula->parse_a1($formulas->{$row}, $row + 1) or next;
            my @columns = $parsed->columns;
            next if grep {!exists $scales->{$_} || $_ == $index} @columns;
            my $text = $parsed->to_jsss(names => $names, scales => $scales, result_scale => $def->{scale} // 1) // next;
            $jsss{$row} = [$parsed->key, $text, \@columns];
        }
    }
    my %plan = (overrides => {}, lost => [], filled => []);
    if (keys %jsss) {
        my (%count, %first);
        for my $row (sort {$a <=> $b} keys %jsss) {
            my $key = $jsss{$row}[0];
            $count{$key}++;
            $first{$key} //= $row;
        }
        my ($key) = sort {$count{$b} <=> $count{$a} || $first{$a} <=> $first{$b}} keys %count;
        my ($text, $operands) = @{$jsss{$first{$key}}}[1, 2];
        # Rows without the formula are empty, with empty operands.
        my $covered = !grep {!exists $formulas->{$_} && !_empty_row($sheet, $index, $operands, $_)} 1 .. $sheet->rows - 1;
        if ($covered) {
            my @rows = grep {$jsss{$_}[0] eq $key} keys %jsss;
            my $numeric = $defs->[$index]{numeric};
            my %filled  = map {$_ => 1}
                grep {my $row = $_; ($numeric->[$row] // 1) == 0 && !grep {$sheet->get($row, $_)} @$operands} @rows;
            if (grep {!$filled{$_} && !$self->_reproduces($text, $defs, $index, $_)} @rows) {
                $plan{mismatch} = $formulas->{$first{$key}};
                $plan{lost} = [sort {$a <=> $b} grep {!$jsss{$_} || $jsss{$_}[0] ne $key} keys %$formulas];
                return \%plan;
            }
            my @others = grep {!$jsss{$_} || $jsss{$_}[0] ne $key} keys %$formulas;
            unless (grep {!$jsss{$_} || !$self->_reproduces($jsss{$_}[1], $defs, $index, $_)} @others) {
                @plan{qw(formula source)} = ($text, $formulas->{$first{$key}});
                $plan{filled} = [sort {$a <=> $b} keys %filled];
            }
        }
    }
    for my $row (sort {$a <=> $b} keys %$formulas) {
        next if defined $plan{formula} && $jsss{$row}[1] eq $plan{formula};
        if ($jsss{$row} && $self->_reproduces($jsss{$row}[1], $defs, $index, $row)) {
            $plan{overrides}{$row} = $jsss{$row}[1];
        }
        else {
            push @{$plan{lost}}, $row;
        }
    }
    return \%plan;
}

# Whether the cell of $index and every operand cell of row $row are empty.
sub _empty_row {
    my ($sheet, $index, $operands, $row) = @_;
    return !grep {$sheet->get($row, $_)} $index, @$operands;
}

# A copy of a numeric column with its values rounded half away from zero
# to the scale of its number format; undef if a value leaves the range.
sub _rounded {
    my ($def) = @_;
    my $shift = $def->{round_shift};
    my %copy  = (%$def, type => 'integer', scale => '1' . '0' x $shift, cells => [], numeric => []);
    delete $copy{no_scale};
    for my $row (0 .. $#{$def->{cells}}) {
        my $cell = $def->{cells}[$row] // next;
        my $stored = $D->round_to_integer($cell->text, $shift) // return undef;
        $copy{cells}[$row]   = Spreadsheet::JSSS::JSON::Number->new($stored);
        $copy{numeric}[$row] = 0 + $stored;
    }
    return \%copy;
}

# Whether the JSSS formula reproduces the stored value of a row, under the
# evaluation rules of version 0.2: if every operand is empty, the result is
# empty.
sub _reproduces {
    my ($self, $text, $defs, $index, $row) = @_;
    my $formula = Spreadsheet::JSSS::Formula->new(expression => $text);
    my %values  = map {$_->{name} => $_->{numeric}[$row]} @$defs;
    my $stored  = $defs->[$index]{numeric}[$row];
    my @operands = $formula->references;
    return !defined $stored if @operands && !grep {defined $values{$_}} @operands;
    my $result  = eval {$formula->evaluate(\%values)};
    return defined $result && defined $stored && $result == $stored;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::Import - build a JSSS workbook from spreadsheet sheets

=head1 SYNOPSIS

    my $import = Spreadsheet::JSSS::Convert::Import->new(sheets => $sheets, file => 'in.xlsx');
    $import->write('in.jsss');
    print $_->as_string, "\n" for @{$import->losses};

=head1 DESCRIPTION

Implements "Import" of F<docs/jsss/conversion.md> on
L<Spreadsheet::JSSS::Convert::Sheet> objects: header detection, type
inference, fixed-point columns with exact decimal shifts, units, column
formulas and overrides. Every translated formula is evaluated on the
imported values of each row with L<Spreadsheet::JSSS::Formula> and kept only
if it reproduces the cached value.

Worksheet files are named after the worksheet: lowercase, runs of other
characters than C<a-z0-9> replaced by C<_>, at most 64 characters, numbered
if taken.

=head1 METHODS

=head2 new

    Spreadsheet::JSSS::Convert::Import->new(sheets => \@sheets, file => $source);

C<file> is the source named in loss diagnostics.

=head2 write

    $import->write($dir);

Creates the workbook directory C<$dir>, which must not exist. Dies with an
error L<Spreadsheet::JSSS::Diagnostic> if a worksheet name or row holds a
surrogate or noncharacter code point, which JSSS does not allow.

=head2 column_names

    my @names = Spreadsheet::JSSS::Convert::Import->column_names(@titles);

Class method. The column names import derives from the header cell texts:
lowercase, every run of characters outside C<a-z0-9> replaced by C<_>, a
leading digit prefixed with C<_>, and duplicates numbered (C<price>,
C<price_2>).

=head2 losses

The import losses after L</write>, as warning
L<Spreadsheet::JSSS::Diagnostic> objects, ordered by worksheet, column and
row. Losses found by the reader stay in the sheets.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Convert::Export>, F<docs/jsss/conversion.md>

=cut
