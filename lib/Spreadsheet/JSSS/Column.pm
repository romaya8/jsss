package Spreadsheet::JSSS::Column;

use Moose;
use B        ();
use JSON::PP ();
use Spreadsheet::JSSS::JSON;
use Spreadsheet::JSSS::Pattern;

my %TYPES = map {$_ => 1} qw(string integer number boolean date time timestamp);
my %COMMON = map {$_ => 1} qw(name type title description nullable unique display width);
my %APPLIES = (
    enum     => {string  => 1, integer => 1, number => 1},
    pattern  => {string  => 1},
    minimum  => {integer => 1, number  => 1, timestamp => 1},
    maximum  => {integer => 1, number  => 1, timestamp => 1},
    scale    => {integer => 1},
    unit     => {integer => 1, number  => 1},
    timezone => {timestamp => 1},
    formula  => {integer => 1},
);

has index      => (is => 'ro', isa => 'Int', required => 1);
has definition => (is => 'ro', required => 1);

# Problems of the definition itself: [severity, message] pairs.
has problems => (is => 'ro', isa => 'ArrayRef', default => sub { [] });
has is_valid => (is => 'rw', isa => 'Bool', default => 0);

has [qw(name type title description display width unit formula pattern)] => (is => 'rw');
has [qw(minimum maximum enum regex)]                               => (is => 'rw');
has nullable => (is => 'rw', default => 1);
has unique   => (is => 'rw', default => 0);
has scale    => (is => 'rw', default => 1);
has timezone => (is => 'rw', default => 'UTC');

sub BUILD {
    my ($self) = @_;
    my $def = $self->definition;
    unless (ref $def eq 'HASH') {
        $self->_problem(error => 'column definition is not an object');
        return;
    }
    my $name = $def->{name};
    if (!defined $name) {
        $self->_problem(error => 'column definition without name');
    }
    elsif (ref $name || $name !~ /\A[a-z_][a-z0-9_]*\z/) {
        $self->_problem(error => 'invalid column name ' . _show($name));
    }
    else {
        $self->name($name);
    }
    my $type = $def->{type};
    if (!defined $type) {
        $self->_problem(error => 'column definition without type');
    }
    elsif (ref $type || !$TYPES{$type}) {
        $self->_problem(error => 'unknown type ' . _show($type));
        undef $type;
    }
    else {
        $self->type($type);
    }
    for my $property (sort keys %$def) {
        next if $property =~ /\Ax-/ || $COMMON{$property} || $property eq 'heading' && $self->index == 0;
        if (!$APPLIES{$property}) {
            $self->_problem(warning => 'unknown property ' . _show($property));
        }
        elsif (defined $type && !$APPLIES{$property}{$type}) {
            $self->_problem(error => "property '$property' does not apply to type $type");
        }
    }
    $self->is_valid(defined $self->name && defined $self->type);
    $self->_check_properties($def) if defined $type;
    return;
}

sub show {
    my ($class, $value) = @_;
    return _show($value);
}

sub _show {
    my ($value) = @_;
    return 'null' unless defined $value;
    return $value->text if ref $value eq 'Spreadsheet::JSSS::JSON::Number';
    return $value ? 'true' : 'false' if JSON::PP::is_bool($value);
    return ref $value eq 'ARRAY' ? 'array' : 'object' if ref $value;
    return Spreadsheet::JSSS::JSON->encode_canonical("$value");
}

sub _problem {
    my ($self, $severity, $message) = @_;
    push @{$self->problems}, [$severity, $message];
    return;
}

sub _check_properties {
    my ($self, $def) = @_;
    my $type = $self->type;
    for my $property (qw(title description display)) {
        next unless exists $def->{$property};
        my $value = $def->{$property};
        if (defined $value && !ref $value) {$self->$property($value)}
        else {$self->_problem(error => "'$property' must be a string")}
    }
    if (exists $def->{width}) {
        my $width = $def->{width};
        if (ref $width eq 'Spreadsheet::JSSS::JSON::Number' && $width->value > 0 && $width->value <= 255) {
            $self->width($width->value);
        }
        else {
            $self->_problem(error => "'width' must be a number greater than 0 and at most 255");
        }
    }
    for my $property (qw(nullable unique)) {
        next unless exists $def->{$property};
        my $value = $def->{$property};
        if (JSON::PP::is_bool($value)) {$self->$property($value ? 1 : 0)}
        else {$self->_problem(error => "'$property' must be true or false")}
    }
    my $applies = sub {exists $def->{$_[0]} && $APPLIES{$_[0]}{$type}};
    if ($applies->('unit')) {
        my $unit = $def->{unit};
        if (defined $unit && !ref $unit) {$self->unit($unit)}
        else {$self->_problem(error => "'unit' must be a string")}
    }
    if ($applies->('scale')) {
        my $scale = $def->{scale};
        if (ref $scale eq 'Spreadsheet::JSSS::JSON::Number' && $scale->text =~ /\A1(0{0,15})\z/) {
            $self->scale(0 + $scale->text);
        }
        else {
            $self->_problem(error => "'scale' must be a power of ten from 1 to 10^15");
        }
    }
    if ($applies->('timezone')) {
        my $zone = $def->{timezone};
        if (defined $zone && !ref $zone && $zone =~ m{\A[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*\z}) {
            $self->timezone($zone);
        }
        else {
            $self->_problem(error => "invalid timezone " . _show($zone));
        }
    }
    if ($applies->('pattern')) {
        my $pattern = $def->{pattern};
        if (!defined $pattern || ref $pattern) {
            $self->_problem(error => "'pattern' must be a string");
        }
        else {
            my ($regex, $error) = Spreadsheet::JSSS::Pattern->compile($pattern);
            if   ($regex) {$self->pattern($pattern); $self->regex($regex)}
            else          {$self->_problem(error => "invalid pattern: $error")}
        }
    }
    if ($applies->('formula')) {
        my $formula = $def->{formula};
        if (defined $formula && !ref $formula) {$self->formula($formula)}
        else {$self->_problem(error => "'formula' must be a string")}
    }
    for my $bound (qw(minimum maximum)) {
        next unless $applies->($bound);
        my $error = $self->_type_error($def->{$bound});
        if   (defined $error) {$self->_problem(error => "invalid '$bound': $error")}
        else                  {$self->$bound($def->{$bound})}
    }
    if (defined $self->minimum && defined $self->maximum && $self->minimum->value > $self->maximum->value) {
        $self->_problem(error => "'minimum' " . $self->minimum->text . " is greater than 'maximum' " . $self->maximum->text);
    }
    if ($applies->('enum')) {
        my $enum = $def->{enum};
        if (ref $enum ne 'ARRAY') {
            $self->_problem(error => "'enum' must be an array");
        }
        elsif (!@$enum) {
            $self->_problem(error => "'enum' must not be empty");
        }
        else {
            my @errors = grep {defined} map {$self->_type_error($_)} @$enum;
            if   (@errors) {$self->_problem(error => "invalid 'enum' value: $errors[0]")}
            else           {$self->enum($enum)}
        }
    }
    return;
}

sub letter {$_[0]->letter_of($_[0]->index)}

sub letter_of {
    my ($class, $index) = @_;
    my $n = $index + 1;
    my $letters = '';
    while ($n > 0) {
        my $rest = ($n - 1) % 26;
        $letters = chr(65 + $rest) . $letters;
        $n = int(($n - 1) / 26);
    }
    return $letters;
}

sub is_calculated {defined $_[0]->formula}

sub kind_of {
    my ($class, $value) = @_;
    return 'null' unless defined $value;
    my $ref = ref $value;
    return 'string' unless $ref;
    return 'number'  if $ref eq 'Spreadsheet::JSSS::JSON::Number';
    return 'boolean' if JSON::PP::is_bool($value);
    return $ref eq 'ARRAY' ? 'array' : 'object';
}

# Type and range of a non-empty value, without constraints.
sub _type_error {
    my ($self, $value) = @_;
    my $type  = $self->type;
    my $found = $self->kind_of($value);
    if ($type eq 'integer' || $type eq 'timestamp') {
        return "expected $type, found $found" unless $found eq 'number';
        my $text = $value->text;
        return "$text is not written as an integer" unless $value->is_integer;
        return "$text is outside the integer range" unless $value->in_integer_range;
        return undef;
    }
    if ($type eq 'number' || $type eq 'boolean') {
        return $found eq $type ? undef : "expected $type, found $found";
    }
    return "expected $type, found $found" unless $found eq 'string';
    if ($type eq 'date') {
        my ($y, $m, $d) = $value =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z/ or return "invalid date " . _show($value);
        my $leap = $y % 4 == 0 && ($y % 100 != 0 || $y % 400 == 0);
        my $days = (31, $leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)[$m - 1];
        return "invalid date " . _show($value) if $y < 1 || $m < 1 || $m > 12 || $d < 1 || $d > $days;
    }
    elsif ($type eq 'time') {
        return "invalid time " . _show($value) unless $value =~ /\A(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]\z/;
    }
    return undef;
}

sub _same_value {
    my ($class, $a, $b) = @_;
    my ($ka, $kb) = ($class->kind_of($a), $class->kind_of($b));
    return 0 unless $ka eq $kb;
    return $a->value == $b->value if $ka eq 'number';
    return ($a ? 1 : 0) == ($b ? 1 : 0) if $ka eq 'boolean';
    return $a eq $b;
}

sub check_value {
    my ($self, $value) = @_;
    return undef unless defined $value;
    if (!ref $value) {
        my $flags = B::svref_2object(\$value)->FLAGS;
        $value = Spreadsheet::JSSS::JSON::Number->new(Spreadsheet::JSSS::JSON::format_number($value))
            if $flags & (B::SVp_IOK | B::SVp_NOK) && !($flags & B::SVp_POK);
    }
    my $error = $self->_type_error($value);
    return $error if defined $error;
    if (defined $self->regex && !Spreadsheet::JSSS::Pattern->match($self->regex, $value)) {
        return 'value ' . _show($value) . ' does not match pattern ' . _show($self->pattern);
    }
    if (ref $value eq 'Spreadsheet::JSSS::JSON::Number') {
        return 'value ' . $value->text . ' below minimum ' . $self->minimum->text
            if defined $self->minimum && $value->value < $self->minimum->value;
        return 'value ' . $value->text . ' above maximum ' . $self->maximum->text
            if defined $self->maximum && $value->value > $self->maximum->value;
    }
    if (defined $self->enum && !grep {$self->_same_value($value, $_)} @{$self->enum}) {
        return 'value ' . _show($value) . ' is not in enum';
    }
    return undef;
}

sub human_value {
    my ($self, $stored) = @_;
    return $stored / $self->scale;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Column - a column definition of a typed worksheet

=head1 SYNOPSIS

    my $column = $sheet->column('price');
    my $error  = $column->check_value(1250);
    my $shown  = $column->human_value(1250);   # 12.5 with scale 100

=head1 DESCRIPTION

Holds one entry of the column definition row and checks single values against
it. Checks that need the whole column, such as C<unique>, belong to
L<Spreadsheet::JSSS::Validator>. The properties are defined in
F<docs/jsss/specification.md>.

=head1 ATTRIBUTES

Each property of the specification is an attribute: C<name>, C<type>,
C<title>, C<description>, C<nullable>, C<unique>, C<enum>, C<pattern>,
C<minimum>, C<maximum>, C<scale> (default 1), C<unit>, C<display>, C<width>,
C<timezone> (default C<UTC>) and C<formula>. In addition:

=over 4

=item index

Position of the column, counted from 0.

=item letter

Spreadsheet column letter (C<A>, C<B>, ..., C<AA>).

=item regex

The C<pattern> compiled by L<Spreadsheet::JSSS::Pattern>, or C<undef>.
Match it with L<Spreadsheet::JSSS::Pattern/match>, not with C<=~>.

=back

=head1 METHODS

=head2 new

    Spreadsheet::JSSS::Column->new(index => $i, definition => $object);

C<definition> is the decoded cell of the column definition row, as
L<Spreadsheet::JSSS::JSON/decode> returns it. The constructor never fails:
problems of the definition are collected in C<problems>.

=head2 letter_of

    Spreadsheet::JSSS::Column->letter_of(27);    # AB

Class method: the column letter of a 0-based index.

=head2 problems

Array reference of C<[$severity, $message]> pairs for the definition itself:
missing or invalid C<name> or C<type>, properties that do not apply to the
type, invalid property values (errors) and unknown properties (warnings).

=head2 is_valid

True if the definition has a valid C<name> and C<type>. Cells of an invalid
column are not checked. The validator also clears it for a duplicate name.

=head2 check_value

    my $message = $column->check_value($value);

Checks type, range, C<pattern>, C<minimum>, C<maximum> and C<enum> of a
non-empty value. Returns C<undef> if the value is acceptable, otherwise an
error message string. C<$value> is a decoded JSON value; a plain Perl scalar
that holds only a number is accepted as a number. C<nullable> and C<unique>
need the whole row or column and are checked by
L<Spreadsheet::JSSS::Validator>.

=head2 kind_of

    my $kind = Spreadsheet::JSSS::Column->kind_of($value);

Returns the JSON kind of a decoded value: C<null>, C<string>, C<number>,
C<boolean>, C<array> or C<object>.

=head2 show

    my $text = Spreadsheet::JSSS::Column->show($value);

Returns a decoded value as it appears in messages: numbers in their source
text, strings in JSON quotes with escapes, so a message stays on one line.

=head2 is_calculated

True if the column has a C<formula>.

=head2 human_value

    my $number = $column->human_value($stored);

Returns the stored value divided by C<scale>, for export and display.

=for Pod::Coverage BUILD

=head1 SEE ALSO

L<Spreadsheet::JSSS::Worksheet>, L<Spreadsheet::JSSS::Formula>

=cut
