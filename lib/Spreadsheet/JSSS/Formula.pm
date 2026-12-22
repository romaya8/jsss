package Spreadsheet::JSSS::Formula;

use Moose;
use Data::Formula 0.03;
use POSIX ();
use Spreadsheet::JSSS::JSON;

my $MAX = 9007199254740991;

has expression => (is => 'ro', isa => 'Str', required => 1);
has columns    => (is => 'ro', isa => 'Maybe[ArrayRef]');
has error      => (is => 'ro', isa => 'Maybe[Str]', lazy => 1, builder => '_build_error');
has _parsed    => (is => 'ro', isa => 'HashRef', lazy => 1, builder => '_build_parsed');
has _engine    => (is => 'ro', lazy => 1, builder => '_build_engine');

# Tokens: names, literals, operators, parentheses; spaces and tabs between.
sub _tokens {
    my ($self) = @_;
    my $text = $self->expression;
    my @tokens;
    pos($text) = 0;
    while (pos($text) < length $text) {
        next if $text =~ /\G[ \t]+/gc;
        if ($text =~ /\G([a-z_][a-z0-9_]*|[0-9]+|[-+*\/()])/gc) {
            push @tokens, $1;
            next;
        }
        die sprintf "syntax error: unexpected character %s at position %d\n",
            Spreadsheet::JSSS::JSON->encode_canonical(substr($text, pos($text), 1)), pos($text) + 1;
    }
    return \@tokens;
}

# Recursive descent over the specification grammar. Returns {names => [...]}
# or {error => MESSAGE}; parsed once per formula.
sub _build_parsed {
    my ($self) = @_;
    my $state = {tokens => undef, i => 0, names => []};
    my $ok    = eval {
        $state->{tokens} = $self->_tokens;
        _expression($state);
        _fail($state) if $state->{i} < @{$state->{tokens}};
        1;
    };
    unless ($ok) {
        (my $error = $@) =~ s/\n\z//;
        return {error => $error};
    }
    my %seen;
    return {names => [grep {!$seen{$_}++} @{$state->{names}}]};
}

sub _fail {
    my ($state) = @_;
    my ($tokens, $i) = @$state{qw(tokens i)};
    die 'syntax error: ' . ($i < @$tokens ? "unexpected '$tokens->[$i]'" : 'unexpected end of formula') . "\n";
}

sub _peek {
    my ($state) = @_;
    return $state->{tokens}[$state->{i}];
}

# Nesting depth is bounded only by the formula length.
no warnings 'recursion';

sub _expression {
    my ($state) = @_;
    _term($state);
    while ((_peek($state) // '') =~ /\A[-+]\z/) {$state->{i}++; _term($state)}
    return;
}

sub _term {
    my ($state) = @_;
    _factor($state);
    while ((_peek($state) // '') =~ m{\A[*/]\z}) {$state->{i}++; _factor($state)}
    return;
}

sub _factor {
    my ($state) = @_;
    $state->{i}++ while (_peek($state) // '') eq '-';
    my $token = _peek($state);
    _fail($state) unless defined $token;
    if ($token eq '(') {
        $state->{i}++;
        _expression($state);
        _fail($state) unless (_peek($state) // '') eq ')';
        $state->{i}++;
    }
    elsif ($token =~ /\A[0-9]+\z/) {
        (my $digits = $token) =~ s/\A0+(?=[0-9])//;
        die "literal $token is outside the integer range\n"
            if length($digits) > 16 || length($digits) == 16 && $digits gt "$MAX";
        $state->{i}++;
    }
    elsif ($token =~ /\A[a-z_]/) {
        push @{$state->{names}}, $token;
        $state->{i}++;
    }
    else {
        _fail($state);
    }
    return;
}

use warnings 'recursion';

sub _build_error {
    my ($self) = @_;
    my $parsed = $self->_parsed;
    return $parsed->{error} if exists $parsed->{error};
    return undef unless $self->columns;
    my %columns = map {defined $_->name ? ($_->name => $_) : ()} grep {$_->is_valid} @{$self->columns};
    for my $name (@{$parsed->{names}}) {
        my $column = $columns{$name};
        return "formula refers to unknown column '$name'" unless $column;
        return "formula refers to column '$name' of type " . $column->type
            unless $column->type =~ /\A(?:integer|number|timestamp)\z/;
    }
    return undef;
}

sub references {@{$_[0]->_parsed->{names} // []}}

sub _build_engine {
    my ($self) = @_;
    return Data::Formula->new(
        formula  => $self->expression,
        max_abs  => $MAX,
        on_error => sub {die "$_[0]\n"},
    );
}

my %MESSAGE = (
    'Illegal division by zero' => 'division by zero',
    'Result exceeds max_abs'   => 'intermediate result out of range',
    'Operand exceeds max_abs'  => 'operand out of range',
);

sub evaluate {
    my ($self, $values) = @_;
    if (defined(my $error = $self->error)) {
        die "$error\n";
    }
    my %operands = map {$_ => $values->{$_} // 0} $self->references;
    for my $name (keys %operands) {
        my $value = $operands{$name};
        die "operand $name is not finite\n" if $value != $value || $value == 9**9**9 || $value == -9**9**9;
    }
    my $result = eval {$self->_engine->calculate(%operands)};
    unless (defined $result) {
        (my $error = $@) =~ s/\n\z//;
        $error =~ s/ at \S+ line \d+\.?\z//;
        die(($MESSAGE{$error} // $error) . "\n");
    }
    return round_half_away($result);
}

sub round_half_away {
    my ($number) = @_;
    $number = $_[1] if @_ > 1;    # called as a method
    my $rounded = POSIX::round($number);
    return $rounded == 0 ? 0 : $rounded;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Formula - parse and evaluate JSSS column formulas

=head1 SYNOPSIS

    my $formula = Spreadsheet::JSSS::Formula->new(
        expression => 'price * quantity',
        columns    => $sheet->columns,
    );
    die $formula->error if defined $formula->error;
    my $total = $formula->evaluate({price => 1250, quantity => 3});

=head1 DESCRIPTION

Parses the formula of a calculated column, checks its column references, and
evaluates it on the operand values of one row. Evaluation uses
L<Data::Formula> in checked binary64 mode. Data::Formula accepts more than
the JSSS grammar, such as decimal literals and arbitrary name tokens, so
this module checks the grammar and the column names itself first. Formulas
are never run through Perl C<eval>.

Evaluation follows the rules in F<docs/jsss/specification.md>. Null operands
count as 0; the rule of version 0.2 that a formula whose operands are all
empty yields an empty result is applied by L<Spreadsheet::JSSS::Validator>
before it calls L</evaluate>. Operands and intermediate results must be
finite and within +/-(2**53-1). The result is rounded once, half away from
zero. C<sprintf> is not used for this, because it rounds half to even.

=head1 METHODS

=head2 new

    Spreadsheet::JSSS::Formula->new(expression => $text, columns => \@columns);

C<columns> is an optional array reference of L<Spreadsheet::JSSS::Column>
objects that the formula may refer to. Without it, only the syntax is
checked.

=head2 error

Returns C<undef> for a valid formula, otherwise a message: a syntax error, a
literal outside the C<integer> range, a name that is not a valid column of
C<columns>, or a column of a type other than C<integer>, C<number> or
C<timestamp>.

=head2 references

Returns the names of the columns the formula uses, each once, in order of
first use.

=head2 evaluate

    my $integer = $formula->evaluate(\%values);

C<%values> maps column names to operand values: the stored value of an input
column, or the evaluation result of a calculated column or override. Returns
the rounded integer.

Dies with a message ending in a newline for an invalid formula, a division
by zero, or an operand or intermediate result that is not finite or leaves the
allowed range.

=head2 round_half_away

    my $integer = Spreadsheet::JSSS::Formula::round_half_away($number);

Rounds to an integer, half away from zero: 2.5 gives 3 and -2.5 gives -3.
Never returns negative zero. May be called as a function or as a method.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Column>, L<Spreadsheet::JSSS::Validator>,
L<Data::Formula>

=cut
