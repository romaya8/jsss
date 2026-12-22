package Spreadsheet::JSSS::Validator;

use Moose;
use feature 'current_sub';
use Path::Tiny ();
use Encode     qw(decode encode);
use Spreadsheet::JSSS::Column;
use Spreadsheet::JSSS::Diagnostic;
use Spreadsheet::JSSS::Formula;
use Spreadsheet::JSSS::JSON;
use Spreadsheet::JSSS::Workbook;
use Spreadsheet::JSSS::Worksheet;

has path      => (is => 'ro', isa => 'Str', required => 1);
has worksheet => (is => 'ro', isa => 'Maybe[Str]');
has strict    => (is => 'ro', isa => 'Bool', default => 0);
has recalc    => (is => 'ro', isa => 'Bool', default => 0);
has index_only => (is => 'ro', isa => 'Bool', default => 0);
has workbook  => (is => 'rw');

# Evaluation results of calculated cells and overrides that differ from the
# stored value: file => {line => {column index => result}}.
has updates => (is => 'ro', isa => 'HashRef', default => sub { {} });

has _diagnostics => (is => 'ro', isa => 'ArrayRef', default => sub { [] });
has _file_rank   => (is => 'ro', isa => 'HashRef', default => sub { {} });

# The newest minor version this validator implements.
my $MINOR = 2;

my %INDEX_PROPERTIES = map {$_ => 1} qw(format version worksheets title description);
my %ENTRY_PROPERTIES = map {$_ => 1} qw(name file description);

sub _quote {Spreadsheet::JSSS::JSON->encode_canonical("$_[0]")}

sub _report {
    my ($self, $severity, $file, $line, $column, $message) = @_;
    push @{$self->_diagnostics},
        Spreadsheet::JSSS::Diagnostic->new(
        file     => $file,
        line     => $line,
        column   => $column,
        severity => $severity,
        message  => $message,
        );
    return;
}

sub run {
    my ($self) = @_;
    $self->_check_workbook;
    my $order = 0;
    my @sorted = map {$_->[0]} sort {
        $a->[1] <=> $b->[1] or $a->[2] cmp $b->[2] or $a->[3] <=> $b->[3] or $a->[4] <=> $b->[4] or $a->[5] <=> $b->[5]
    } map {
        my $rank = $self->_file_rank->{$_->file};
        [$_, defined $rank ? $rank : 1e9, defined $rank ? '' : $_->file, $_->line // 0, $_->column_rank, $order++]
    } @{$self->_diagnostics};
    return \@sorted;
}

sub _check_workbook {
    my ($self) = @_;
    my $path = $self->path;
    $self->_file_rank->{$path} = -1;
    my $fs_path = encode('UTF-8', $path);
    unless (-e $fs_path) {
        $self->_report(error => $path, undef, undef, 'workbook does not exist');
        return;
    }
    unless (-d $fs_path) {
        $self->_report(error => $path, undef, undef, 'workbook is not a directory');
        return;
    }
    $self->_report(error => $path, undef, undef, "workbook name does not end in '.jsss'")
        unless Path::Tiny::path($path)->basename =~ /\.jsss\z/;
    $self->_file_rank->{'index.json'} = 0;
    my $entries = $self->_check_index or return;

    my @sheets;
    my %listed;
    for my $entry (@$entries) {
        $listed{$entry->{file}} = 1;
        next if defined $self->worksheet && $entry->{name} ne $self->worksheet;
        next unless $entry->{exists};
        push @sheets,
            Spreadsheet::JSSS::Worksheet->new(
            name => $entry->{name},
            file => $entry->{file},
            path => Path::Tiny::path($path, $entry->{file})->stringify,
            );
    }
    if (defined $self->worksheet && !grep {$_->{name} eq $self->worksheet} @$entries) {
        $self->_report(error => 'index.json', undef, undef, "no worksheet named " . _quote($self->worksheet));
    }
    my $rank = 1;
    $self->_file_rank->{$_->file} //= $rank++ for @sheets;
    $self->workbook(Spreadsheet::JSSS::Workbook->new(path => $path, index => $self->{_index}, worksheets => \@sheets));
    return if $self->index_only;
    $self->_check_worksheet($_) for @sheets;

    unless (defined $self->worksheet) {
        for my $file (sort map {decode('UTF-8', $_->basename)} Path::Tiny::path($fs_path)->children(qr/\.jsonl\z/)) {
            next if $listed{$file};
            $self->_report(warning => $file, undef, undef, 'worksheet file not listed in index.json');
        }
    }
    return;
}

sub _read_json_file {
    my ($self, $file, $label) = @_;
    my $bytes = Path::Tiny::path(encode('UTF-8', $file))->slurp_raw;
    if ($bytes =~ s/\A\xEF\xBB\xBF//) {
        $self->_report(error => $label, undef, undef, 'byte order mark');
    }
    my ($text, $utf8_error) = Spreadsheet::JSSS::JSON->decode_utf8($bytes);
    unless (defined $text) {
        $self->_report(error => $label, undef, undef, $utf8_error);
        return;
    }
    my $value = eval {Spreadsheet::JSSS::JSON->decode($text)};
    unless ($@ eq '') {
        (my $message = $@) =~ s/\n\z//;
        $self->_report(error => $label, undef, undef, $message);
        return;
    }
    return \$value;
}

sub _check_index {
    my ($self) = @_;
    my $file = Path::Tiny::path($self->path, 'index.json');
    unless (-f encode('UTF-8', $file)) {
        $self->_report(error => 'index.json', undef, undef, 'index.json is missing');
        return;
    }
    my $error = sub {$self->_report(error => 'index.json', undef, undef, $_[0])};
    my $value = $self->_read_json_file($file, 'index.json') or return;
    my $index = $$value;
    unless (ref $index eq 'HASH') {
        $error->('index.json is not a JSON object');
        return;
    }
    $self->{_index} = $index;
    for my $property (sort keys %$index) {
        next if $INDEX_PROPERTIES{$property} || $property =~ /\Ax-/;
        $self->_report(warning => 'index.json', undef, undef, 'unknown property ' . _quote($property));
    }
    if (!exists $index->{format}) {
        $error->("missing 'format'");
    }
    elsif (ref $index->{format} || ($index->{format} // '') ne 'JSSS') {
        $error->("'format' must be \"JSSS\"");
    }
    my $version = $index->{version};
    if (!exists $index->{version}) {
        $error->("missing 'version'");
    }
    elsif (!defined $version || ref $version || $version !~ /\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z/) {
        $error->("'version' must be a string \"MAJOR.MINOR\"");
    }
    elsif ($1 != 0) {
        $error->("unsupported major version in \"$version\"");
    }
    else {
        $self->{_minor} = $2;
        $self->_report(warning => 'index.json', undef, undef, "version \"$version\" is newer than 0.$MINOR")
            if $2 > $MINOR;
    }
    for my $property (qw(title description)) {
        next unless exists $index->{$property};
        my $value = $index->{$property};
        $error->("'$property' must be a string") if !defined $value || ref $value;
    }
    my $worksheets = $index->{worksheets};
    if (!exists $index->{worksheets}) {
        $error->("missing 'worksheets'");
        return;
    }
    if (ref $worksheets ne 'ARRAY') {
        $error->("'worksheets' must be an array");
        return;
    }
    unless (@$worksheets) {
        $error->("'worksheets' must not be empty");
        return;
    }
    my (@entries, %names, %files);
    for my $i (0 .. $#$worksheets) {
        my $entry = $worksheets->[$i];
        my $label = 'worksheet entry ' . ($i + 1);
        unless (ref $entry eq 'HASH') {
            $error->("$label is not an object");
            next;
        }
        for my $property (sort keys %$entry) {
            next if $ENTRY_PROPERTIES{$property} || $property =~ /\Ax-/;
            $self->_report(warning => 'index.json', undef, undef, "$label: unknown property " . _quote($property));
        }
        my $ok = 1;
        my ($name, $file) = @$entry{qw(name file)};
        if (!exists $entry->{name}) {
            $error->("$label: missing 'name'");
            $ok = 0;
        }
        elsif (!defined $name || ref $name || $name eq '') {
            $error->("$label: 'name' must be a non-empty string");
            $ok = 0;
        }
        elsif ($names{$name}++) {
            $error->("$label: duplicate worksheet name " . _quote($name));
            $ok = 0;
        }
        if (!exists $entry->{file}) {
            $error->("$label: missing 'file'");
            $ok = 0;
        }
        elsif (!defined $file || ref $file || $file !~ /\.jsonl\z/ || $file =~ m{[/\\\x00-\x1F\x7F]} || $file =~ /\A\./) {
            $error->("$label: 'file' must be a plain file name ending in '.jsonl'");
            $ok = 0;
        }
        elsif ($files{$file}++) {
            $error->("$label: duplicate worksheet file " . _quote($file));
            $ok = 0;
        }
        if (exists $entry->{description} && (!defined $entry->{description} || ref $entry->{description})) {
            $error->("$label: 'description' must be a string");
        }
        next unless $ok;
        my $exists = -f encode('UTF-8', Path::Tiny::path($self->path, $file));
        $error->("$label: worksheet file " . _quote($file) . " does not exist") unless $exists;
        push @entries, {name => $name, file => $file, exists => $exists};
    }
    # Files of invalid entries count as listed, so they are not reported twice.
    push @entries, map {{name => "\0", file => $_, exists => 0}}
        grep {!ref && defined} map {ref eq 'HASH' ? $_->{file} : ()} @$worksheets;
    return \@entries;
}

sub _check_worksheet {
    my ($self, $sheet) = @_;
    my $file = $sheet->file;
    my $err  = sub {my ($line, $column, $message) = @_; $self->_report(error => $file, $line, $column, $message)};
    my $warn = sub {my ($line, $column, $message) = @_; $self->_report(warning => $file, $line, $column, $message)};
    my @valid_lines;
    for my $number (1 .. $sheet->line_count) {
        my $parsed = $sheet->parse_line($number);
        $err->($number, undef, $_) for @{$parsed->{errors}};
        push @valid_lines, $number if $parsed->{value};
    }

    my $columns = $sheet->columns;
    my ($seen_data, $seen_definition);
    my @data_lines;
    for my $number (@valid_lines) {
        my $cells = $sheet->cells($number);
        unless ($sheet->is_header_row($number)) {
            $seen_data = 1;
            push @data_lines, $number;
            next;
        }
        if ($seen_data) {
            $err->($number, undef, 'header row after a data row');
            next;
        }
        my $heading = $cells->[0]{heading};
        unless (ref $heading eq 'Spreadsheet::JSSS::JSON::Number' && $heading->text =~ /\A[1-9][0-9]*\z/) {
            $err->($number, 'A', "'heading' must be a positive integer");
            next;
        }
        if ($heading->text eq '1') {
            if ($seen_definition) {
                $err->($number, undef, 'second column definition row');
                next;
            }
            $seen_definition = 1;
            $self->_check_definitions($sheet, $number);
            next;
        }
        if ($seen_definition) {
            $err->($number, undef, 'title row after the column definition row');
        }
        elsif (!$sheet->is_typed) {
            $err->($number, undef, 'title row without a column definition row');
        }
        elsif (@$cells > @$columns) {
            $err->($number, _letter(scalar @$columns), 'title row longer than the column count');
        }
        for my $i (0 .. $#$cells) {
            my $cell = $cells->[$i];
            next unless defined $cell;
            if (ref $cell ne 'HASH') {
                $err->($number, _letter($i), 'title cell must be null or an object');
                next;
            }
            for my $property (sort keys %$cell) {
                next if $property =~ /\Ax-/ || $property eq 'title' || $property eq 'heading' && $i == 0;
                $warn->($number, _letter($i), 'unknown property ' . _quote($property));
            }
            $err->($number, _letter($i), "'title' must be a string")
                if exists $cell->{title} && (!defined $cell->{title} || ref $cell->{title});
        }
    }
    $self->_check_rows($sheet, \@data_lines);
    return;
}

sub _check_definitions {
    my ($self, $sheet, $number) = @_;
    my $file    = $sheet->file;
    my $columns = $sheet->columns;
    my %names;
    for my $column (@$columns) {
        for my $problem (@{$column->problems}) {
            $self->_report($problem->[0], $file, $number, $column->letter, $problem->[1]);
        }
        next unless defined $column->name;
        if ($names{$column->name}++) {
            $self->_report(error => $file, $number, $column->letter, 'duplicate column name "' . $column->name . '"');
            $column->is_valid(0);
        }
    }
    my %formulas;
    for my $column (grep {$_->is_valid && $_->is_calculated} @$columns) {
        my $formula = Spreadsheet::JSSS::Formula->new(expression => $column->formula, columns => $columns);
        if (defined $formula->error) {
            $self->_report(error => $file, $number, $column->letter, $formula->error);
            next;
        }
        $formulas{$column->index} = $formula;
    }
    my %index_of = map {defined $_->name ? ($_->name => $_->index) : ()} grep {$_->is_valid} @$columns;
    my %edges    = map {my $i = $_; ($i => [grep {exists $formulas{$_}} map {$index_of{$_}} $formulas{$i}->references])} keys %formulas;
    for my $i (sort {$a <=> $b} _cyclic(\%edges)) {
        $self->_report(error => $file, $number, $columns->[$i]->letter, 'formula cycle through column ' . $columns->[$i]->name);
        delete $formulas{$i};
    }
    $self->{_formulas}{$file} = \%formulas;
    $self->{_index_of}{$file} = \%index_of;
    return;
}

# Nodes that lie on a cycle of the graph node => [successors].
sub _cyclic {
    my ($edges) = @_;
    my @cyclic;
    for my $start (keys %$edges) {
        my @stack = @{$edges->{$start}};
        my %seen;
        while (@stack) {
            my $node = pop @stack;
            if ($node eq $start) {push @cyclic, $start; last}
            next if $seen{$node}++;
            push @stack, @{$edges->{$node} // []};
        }
    }
    return @cyclic;
}

sub _check_rows {
    my ($self, $sheet, $data_lines) = @_;
    my $file    = $sheet->file;
    my $columns = $sheet->columns;
    my $typed   = $sheet->is_typed;
    my $err     = sub {$self->_report(error => $file, @_)};
    my %seen;
    # Returns true if the value repeats an earlier one.
    my $unique = sub {
        my ($number, $column, $value) = @_;
        return 0 unless $column->unique;
        my $i   = $column->index;
        my $key = _key($value);
        unless (exists $seen{$i}{$key}) {
            $seen{$i}{$key} = $number;
            return 0;
        }
        $err->($number, $column->letter, 'repeated value in unique column, first in line ' . $seen{$i}{$key});
        return 1;
    };
    for my $number (@$data_lines) {
        my $cells = $sheet->cells($number);
        next unless @$cells;
        if ($typed && @$cells > @$columns) {
            $err->($number, _letter(scalar @$columns), 'more cells than columns');
        }
        unless ($typed) {
            for my $i (0 .. $#$cells) {
                my $kind = Spreadsheet::JSSS::Column->kind_of($cells->[$i]);
                if ($kind eq 'array') {
                    $err->($number, _letter($i), 'cell is an array');
                }
                elsif ($kind eq 'object') {
                    $err->($number, _letter($i),
                        exists $cells->[$i]{formula} ? 'formula override in a headerless worksheet' : 'cell is an object');
                }
            }
            next;
        }
        my (%invalid, %nodes);
        for my $column (@$columns) {
            my $i      = $column->index;
            my $cell   = $cells->[$i];
            my $letter = $column->letter;
            my $kind   = Spreadsheet::JSSS::Column->kind_of($cell);
            if ($kind eq 'array') {
                $err->($number, $letter, 'cell is an array');
                $invalid{$i} = 1;
                next;
            }
            if ($kind eq 'object') {
                $nodes{$i} = $self->_check_override($sheet, $number, $column, $cell);
                next;
            }
            next unless $column->is_valid;
            if ($column->is_calculated) {
                $nodes{$i} = {formula => $self->{_formulas}{$file}{$column->index}, stored => $cell, column => $column};
                next;
            }
            if (!defined $cell) {
                unless ($column->nullable) {
                    $err->($number, $letter, 'empty cell in a non-nullable column');
                    $invalid{$i} = 1;
                }
                next;
            }
            if (defined(my $error = $column->check_value($cell))) {
                $err->($number, $letter, $error);
                $invalid{$i} = 1;
                next;
            }
            $invalid{$i} = 1 if $unique->($number, $column, $cell);
        }
        $self->_evaluate_row($sheet, $number, \%nodes, \%invalid, $unique);
    }
    return;
}

sub _letter {Spreadsheet::JSSS::Column->letter_of($_[0])}

sub _key {
    my ($value) = @_;
    my $kind = Spreadsheet::JSSS::Column->kind_of($value);
    return $kind eq 'number' ? 'n' . Spreadsheet::JSSS::JSON::format_number($value->value) : $kind eq 'boolean' ? 'b' . ($value ? 1 : 0) : "s$value";
}

my %OVERRIDE_PROPERTIES = (formula => 1, value => 1);

sub _check_override {
    my ($self, $sheet, $number, $column, $cell) = @_;
    my $file   = $sheet->file;
    my $letter = $column->letter;
    my $err    = sub {$self->_report(error => $file, $number, $letter, $_[0])};
    my $node   = {column => $column, override => 1, stored => $cell->{value}};
    unless (exists $cell->{formula} || exists $cell->{value}) {
        $err->('cell is an object');
        return {%$node, broken => 1};
    }
    $self->_report(($self->strict ? 'error' : 'warning'), $file, $number, $letter, 'formula override');
    for my $property (sort keys %$cell) {
        next if $OVERRIDE_PROPERTIES{$property} || $property =~ /\Ax-/;
        $self->_report(warning => $file, $number, $letter, 'unknown property ' . _quote($property) . ' in formula override');
    }
    return {%$node, broken => 1} unless $column->is_valid;
    my $broken = 0;
    if ($column->type ne 'integer') {
        $err->('formula override in a column of type ' . $column->type);
        return {%$node, broken => 1};
    }
    my $text = $cell->{formula};
    if (!exists $cell->{formula}) {
        $err->("override without 'formula'");
        return {%$node, broken => 1};
    }
    if (!defined $text || ref $text) {
        $err->("override 'formula' must be a string");
        return {%$node, broken => 1};
    }
    my $formula = Spreadsheet::JSSS::Formula->new(expression => $text, columns => $sheet->columns);
    if (defined $formula->error) {
        $err->('override: ' . $formula->error);
        return {%$node, broken => 1};
    }
    my $value = $cell->{value};
    if (!exists $cell->{value}) {
        $err->("override without 'value'");
        $broken = 1;
    }
    elsif (defined $value || !$self->_empty_results
        and Spreadsheet::JSSS::Column->kind_of($value) ne 'number' || !$value->is_integer || !$value->in_integer_range)
    {
        $err->("override 'value' must be an integer");
        $broken = 1;
    }
    return {%$node, formula => $formula, broken => $broken};
}

# Whether a formula with only empty operands yields an empty result
# (version 0.2 and later).
sub _empty_results {($_[0]{_minor} // 0) >= 2}

sub _evaluate_row {
    my ($self, $sheet, $number, $nodes, $invalid, $unique) = @_;
    my $file    = $sheet->file;
    my $columns = $sheet->columns;
    my $index_of = $self->{_index_of}{$file};

    # Column definitions are acyclic once checked; only an override can add
    # a cycle within a row.
    my %edges;
    if (grep {$_->{override}} values %$nodes) {
        for my $i (keys %$nodes) {
            my $formula = $nodes->{$i}{formula} or next;
            $edges{$i} = [grep {defined && exists $nodes->{$_} && $nodes->{$_}{formula}} map {$index_of->{$_}} $formula->references];
        }
    }
    my %failed;
    for my $i (_cyclic(\%edges)) {
        $failed{$i} = 1;
        next unless $nodes->{$i}{override};
        $self->_report(error => $file, $number, $columns->[$i]->letter, 'formula cycle through this override');
    }

    my %result;
    my $EMPTY = \'empty';    # the result of a formula whose operands are all empty
    my $evaluate = sub {
        my ($i) = @_;
        return $result{$i} if exists $result{$i};
        return undef if $failed{$i};
        my $node    = $nodes->{$i};
        my $formula = $node->{formula};
        $failed{$i} = 1;    # until evaluated; also guards against cycles
        return undef unless $formula;
        my %values;
        my $filled = 0;
        for my $name ($formula->references) {
            my $j = $index_of->{$name};
            if (exists $nodes->{$j}) {
                my $value = __SUB__->($j);
                return undef unless defined $value;
                next if ref $value;
                $values{$name} = $value;
                $filled++;
                next;
            }
            return undef if $invalid->{$j} || $columns->[$j]->is_calculated;
            my $cell = $sheet->cells($number)->[$j];
            next unless defined $cell;
            $values{$name} = $cell->value;
            $filled++;
        }
        my $column = $node->{column};
        my $letter = $column->letter;
        if (!$filled && $formula->references && $self->_empty_results) {
            unless ($column->nullable) {
                $self->_report(error => $file, $number, $letter, 'empty result in a non-nullable column');
                return undef;
            }
            return undef if $node->{broken};
            if (defined $node->{stored}) {
                $self->updates->{$file}{$number}{$i} = undef;
                $self->_report(error => $file, $number, $letter,
                    'stale value ' . Spreadsheet::JSSS::Column->show($node->{stored}) . ', expected null')
                    unless $self->recalc;
            }
            delete $failed{$i};
            return $result{$i} = $EMPTY;
        }
        my $value  = eval {$formula->evaluate(\%values)};
        unless (defined $value) {
            (my $error = $@) =~ s/\n\z//;
            $self->_report(error => $file, $number, $letter, $error);
            return undef;
        }
        my $text   = sprintf '%.0f', $value;
        my $result = Spreadsheet::JSSS::JSON::Number->new($text);
        if (defined(my $error = $column->check_value($result))) {
            $self->_report(error => $file, $number, $letter, "result $error");
            return undef;
        }
        return undef if $unique->($number, $column, $result);
        return undef if $node->{broken};
        my $stored = $node->{stored};
        my $current = Spreadsheet::JSSS::Column->kind_of($stored) eq 'number' && $stored->is_integer
            && $stored->in_integer_range && $stored->value == $value;
        unless ($current) {
            $self->updates->{$file}{$number}{$i} = $text;
            $self->_report(error => $file, $number, $letter,
                'stale value ' . Spreadsheet::JSSS::Column->show($stored) . ", expected $text")
                unless $self->recalc;
        }
        delete $failed{$i};
        return $result{$i} = $value;
    };
    $evaluate->($_) for sort {$a <=> $b} keys %$nodes;
    return;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Validator - check a workbook against the JSSS specification

=head1 SYNOPSIS

    my $validator = Spreadsheet::JSSS::Validator->new(
        path      => 'inventory.jsss',
        worksheet => 'Products',
        strict    => 1,
    );
    my $diagnostics = $validator->run;

=head1 DESCRIPTION

Checks C<index.json>, headers, cell values, calculated values and column-wide
conditions such as C<unique>. It resolves the evaluation order of calculated
columns within each worksheet and reports dependency cycles. The validator
reads only and never modifies the workbook.

=head1 METHODS

=head2 new

    Spreadsheet::JSSS::Validator->new(
        path => $dir, strict => $bool, worksheet => $name,
        recalc => $bool, index_only => $bool);

C<path> is the workbook directory. With C<worksheet>, only F<index.json> and
that worksheet are checked; a name that the index does not contain gives an
error diagnostic for F<index.json>. With C<strict>, formula overrides are
errors instead of warnings. With C<recalc>, stale values are not reported;
they are collected in L</updates> instead. With C<index_only>, only the
workbook path and F<index.json> are checked, as L<Spreadsheet::JSSS/open>
needs.

=head2 run

    my $diagnostics = $validator->run;

Returns an array reference of L<Spreadsheet::JSSS::Diagnostic> objects,
located and ordered as the specification defines: by file, line and column.
Diagnostics at the same location keep the order in which they were found.
Croaks only if a file cannot be read.

=head2 workbook

After L</run>, the L<Spreadsheet::JSSS::Workbook> with the checked
worksheets, or C<undef> if the index is unusable.

=head2 updates

After L</run>, the evaluation results that differ from the stored values:
C<< {FILE => {LINE => {COLUMN_INDEX => RESULT}}} >>, with the result as integer
text. Overrides with errors and cells that cannot be evaluated are not
included.

=head1 SEE ALSO

L<Spreadsheet::JSSS>, L<Spreadsheet::JSSS::Diagnostic>

=cut
