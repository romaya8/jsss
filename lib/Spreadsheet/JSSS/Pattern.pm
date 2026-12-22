package Spreadsheet::JSSS::Pattern;

use strict;
use warnings;
use Spreadsheet::JSSS::JSON;

my $SYNTAX = quotemeta '\\^$.|?*+()[]{}/';
my %CLASS  = (
    d => [[0x30, 0x39]],
    w => [[0x30, 0x39], [0x41, 0x5A], [0x5F, 0x5F], [0x61, 0x7A]],
);
my %CONTROL = (t => 9, n => 10, r => 13);
my $MAX_COUNT = 1000;
my $MAX_DEPTH = 50;

# Returns (regex, undef) for a valid pattern, or (undef, message).
sub compile {
    my ($class, $pattern) = @_;
    my $parser = bless {text => $pattern, pos => 0, quantifiers => 0, depth => 0}, $class;
    my $perl   = eval {
        my $result = $parser->_disjunction;
        $parser->_fail('unmatched )') if $parser->{pos} < length $pattern;
        $result;
    };
    return (undef, $@ =~ s/\n\z//r) unless defined $perl;
    # RE2 runs in UTF-8 mode only for a pattern stored as UTF-8.
    utf8::upgrade($perl);
    my $regex = eval {
        use re::engine::RE2 -strict => 1;
        qr/$perl/;
    };
    return ($regex, undef) if $regex;
    return (undef, 'pattern too large') if $@ =~ /\Apattern too large/;
    die $@;
}

sub match {
    my ($class, $regex, $value) = @_;
    utf8::upgrade($value);    # a copy; RE2 reads a Latin-1 value as UTF-8
    return $value =~ $regex;
}

sub _fail {
    my ($self, $message) = @_;
    die "$message at position " . ($self->{pos} + 1) . "\n";
}

sub _peek {substr($_[0]{text}, $_[0]{pos}, 1)}

sub _next {substr($_[0]{text}, $_[0]{pos}++, 1)}

sub _at_end {$_[0]{pos} >= length $_[0]{text}}

sub _disjunction {
    my ($self) = @_;
    my @alternatives = ($self->_alternative);
    while (!$self->_at_end && $self->_peek eq '|') {
        $self->{pos}++;
        push @alternatives, $self->_alternative;
    }
    return join '|', @alternatives;
}

sub _alternative {
    my ($self) = @_;
    my $result = '';
    until ($self->_at_end || $self->_peek =~ /[|)]/) {
        my $char = $self->_peek;
        if ($char eq '^' || $char eq '$') {
            $self->{pos}++;
            $result .= $char eq '^' ? '\A' : '\z';
            $self->_fail('quantifier after an anchor') if !$self->_at_end && $self->_peek =~ /[*+?{]/;
            next;
        }
        # A group repeated by anything but ? must not contain a quantifier.
        my $before     = $self->{quantifiers};
        my $atom       = $self->_atom;
        my $start      = $self->{pos};
        my $quantifier = $self->_quantifier;
        if ($quantifier ne '') {
            if ($quantifier ne '?' && $self->{quantifiers} > $before) {
                $self->{pos} = $start;
                $self->_fail('repeated group contains a quantifier');
            }
            $self->{quantifiers}++;
        }
        $result .= $atom . $quantifier;
    }
    return $result;
}

sub _atom {
    my ($self) = @_;
    my $char = $self->_next;
    if ($char eq '(') {
        $self->{pos}--, $self->_fail("groups nested deeper than $MAX_DEPTH") if $self->{depth} >= $MAX_DEPTH;
        $self->{depth}++;
        if ($self->_peek eq '?') {
            $self->_fail('unsupported group') unless substr($self->{text}, $self->{pos}, 2) eq '?:';
            $self->{pos} += 2;
        }
        my $inner = $self->_disjunction;
        $self->_fail('missing )') if $self->_at_end;
        $self->{pos}++;
        $self->{depth}--;
        return "(?:$inner)";
    }
    return $self->_class if $char eq '[';
    return '[^\n\r\x{2028}\x{2029}]' if $char eq '.';
    if ($char eq '\\') {
        my $escape = $self->_escape(0);
        return ref $escape ? _set($escape->[0], $escape->[1]) : _char($escape);
    }
    $self->{pos}--, $self->_fail("unescaped '$char'") if $char =~ /[$SYNTAX]/;
    return _char(ord $char);
}

# Reads the character after a backslash. Returns a code point, or
# [negated, ranges] for \d \D \w \W.
sub _escape {
    my ($self, $in_class) = @_;
    $self->_fail('pattern ends with a backslash') if $self->_at_end;
    my $char = $self->_next;
    return [$char eq 'D' || $char eq 'W', $CLASS{lc $char}] if $char =~ /^[dDwW]$/;
    return $CONTROL{$char} if exists $CONTROL{$char};
    return ord $char if $char =~ /[$SYNTAX]/ || $in_class && $char eq '-';
    $self->{pos} -= 2;
    $self->_fail('unsupported escape ' . Spreadsheet::JSSS::JSON->encode_canonical("\\$char"));
}

sub _quantifier {
    my ($self) = @_;
    return '' if $self->_at_end;
    my $quantifier;
    if ($self->_peek =~ /[*+?]/) {
        $quantifier = $self->_next;
    }
    elsif ($self->_peek eq '{') {
        my ($text, $min, $comma, $max) = substr($self->{text}, $self->{pos}) =~ /\A(\{([0-9]+)(,)?([0-9]*)\})/
            or $self->_fail("unescaped '{'");
        $self->_fail("quantifier count above $MAX_COUNT") if $min > $MAX_COUNT || length $max && $max > $MAX_COUNT;
        $self->_fail('quantifier minimum greater than maximum') if length $max && $min > $max;
        $self->{pos} += length $text;
        $quantifier = $text;
    }
    else {
        return '';
    }
    $self->_fail('lazy or repeated quantifier') if !$self->_at_end && $self->_peek =~ /[*+?{]/;
    return $quantifier;
}

sub _class {
    my ($self) = @_;
    my $negated = 0;
    if (!$self->_at_end && $self->_peek eq '^') {
        $negated = 1;
        $self->{pos}++;
    }
    my @ranges;
    my $count = 0;
    while (1) {
        $self->_fail('missing ]') if $self->_at_end;
        last if $self->_peek eq ']';
        my $first = $self->_class_member;
        $count++;
        if (!ref $first && substr($self->{text}, $self->{pos}, 1) eq '-' && substr($self->{text}, $self->{pos} + 1, 1) ne ']') {
            $self->{pos}++;
            my $last = $self->_class_member;
            $self->_fail('range with a character class') if ref $last;
            $self->_fail('range out of order') if $first > $last;
            push @ranges, [$first, $last];
        }
        elsif (ref $first) {
            push @ranges, $first->[0] ? @{_complement($first->[1])} : @{$first->[1]};
        }
        else {
            push @ranges, [$first, $first];
        }
    }
    $self->{pos}++;
    $self->_fail('empty character class') unless $count;
    return _set($negated, \@ranges);
}

sub _class_member {
    my ($self) = @_;
    my $char = $self->_next;
    return $self->_escape(1) if $char eq '\\';
    $self->{pos}--, $self->_fail("unescaped '$char' in a character class") if $char =~ /[\[\]\^\-]/;
    return ord $char;
}

sub _complement {
    my ($ranges) = @_;
    my @result;
    my $next = 0;
    for my $range (sort {$a->[0] <=> $b->[0]} @$ranges) {
        push @result, [$next, $range->[0] - 1] if $range->[0] > $next;
        $next = $range->[1] + 1 if $range->[1] + 1 > $next;
    }
    push @result, [$next, 0x10FFFF] if $next <= 0x10FFFF;
    return \@result;
}

sub _char {sprintf '\x{%X}', $_[0]}

sub _set {
    my ($negated, $ranges) = @_;
    return '[' . ($negated ? '^' : '') . join('', map {_char($_->[0]) . ($_->[1] > $_->[0] ? '-' . _char($_->[1]) : '')} @$ranges) . ']';
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Pattern - check and translate JSSS column patterns

=head1 SYNOPSIS

    my ($regex, $error) = Spreadsheet::JSSS::Pattern->compile('^[A-Z]{3}-[0-9]{4}$');
    die $error if defined $error;
    print "match\n" if Spreadsheet::JSSS::Pattern->match($regex, 'BAT-0001');

=head1 DESCRIPTION

A column C<pattern> uses a subset of ECMAScript regular expressions, defined
in F<docs/jsss/specification.md>. This module parses that subset and builds an
equivalent regular expression from the parse, never from the pattern text,
so Perl-only constructs such as C<(?{...})> cannot reach the regex engine.

The expression is compiled with RE2 through L<re::engine::RE2>, which
matches in time linear in the length of the value. A crafted pattern cannot
make matching backtrack, as it can with Perl's own engine. RE2 is used in
strict mode: there is no fallback to Perl's engine.

The translation keeps the ECMAScript meaning where Perl differs: C<^> and
C<$> match only at the start and end of the value (C<\A>, C<\z>), so C<$>
does not match before a final line break; C<.> excludes LF, CR, U+2028 and
U+2029; C<\d> and C<\w> are ASCII only. Every character is written as a
C<\x{...}> escape.

=head1 METHODS

=head2 compile

    my ($regex, $error) = Spreadsheet::JSSS::Pattern->compile($pattern);

Returns a compiled regular expression and C<undef>, or C<undef> and a
message for a pattern outside the subset, such as a lazy quantifier, a
quantifier count above 1000, a group repeated with C<*>, C<+> or C<{...}>
that contains a quantifier, groups nested deeper than 50, an unescaped C<{>, C<\s>, or a range out of
order. A valid pattern whose compiled program exceeds the RE2 memory limit
gives the message C<pattern too large>. The regex matches anywhere in a
value, as the specification requires; anchors restrict it.

=head2 match

    my $matched = Spreadsheet::JSSS::Pattern->match($regex, $value);

Returns true if C<$regex> from L</compile> matches the character string
C<$value>. Use this method rather than C<=~>: RE2 reads a value stored as
Latin-1 byte by byte, so C<match> upgrades a copy of the value to UTF-8
first.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Column>, L<re::engine::RE2>

=cut
