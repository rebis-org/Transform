#include <string.h>

#include "exclusion.h"

struct re_ast {
	uint8_t op;
	uint8_t ch;
	uint8_t class_index;
	uint16_t a;
	uint16_t b;
};

struct re_parser {
	const char *pattern;
	size_t length;
	size_t cursor;
	bool case_insensitive;
	struct re_ast ast[KERNEL_EXCLUSION_MAX_PATTERN * 2];
	uint16_t ast_count;
	uint8_t classes[KERNEL_EXCLUSION_MAX_CLASSES][32];
	uint16_t class_count;
	bool overflow;
};

static uint16_t re_ast_node(struct re_parser *p, uint8_t op, uint8_t ch,
			    uint8_t class_index, uint16_t a, uint16_t b)
{
	if (p->ast_count >= KERNEL_EXCLUSION_MAX_PATTERN * 2) {
		p->overflow = true;
		return UINT16_MAX;
	}
	const uint16_t index = p->ast_count++;
	p->ast[index] = (struct re_ast){
		.op = op, .ch = ch, .class_index = class_index, .a = a, .b = b
	};
	return index;
}

static uint16_t re_ast_leaf(struct re_parser *p, uint8_t op, uint8_t ch,
			    uint8_t class_index)
{
	return re_ast_node(p, op, ch, class_index, UINT16_MAX, UINT16_MAX);
}

static bool re_peek(const struct re_parser *p, char ch)
{
	if (p->cursor >= p->length || p->pattern[p->cursor] != ch) {
		return false;
	}
	return true;
}

static bool re_take(struct re_parser *p, char ch)
{
	if (re_peek(p, ch)) {
		p->cursor++;
		return true;
	}
	return false;
}

static int re_escape_value(char ch)
{
	switch (ch) {
	case 'n':
		return '\n';
	case 't':
		return '\t';
	case 'r':
		return '\r';
	default:
		break;
	}

	if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
	    (ch >= '0' && ch <= '9')) {
		return -1;
	}
	return (uint8_t)ch;
}

struct krange {
	uint8_t low;
	uint8_t high;
};

#define KRANGE() { 0xFF, 0xFF }
static const struct krange re_digits[] = { { '0', '9' }, KRANGE() };
static const struct krange re_upper[] = { { 'A', 'Z' }, KRANGE() };
static const struct krange re_lower[] = { { 'a', 'z' }, KRANGE() };
static const struct krange re_alpha[] = { { 'A', 'Z' },
					  { 'a', 'z' },
					  KRANGE() };
static const struct krange re_alnum[] = {
	{ '0', '9' }, { 'A', 'Z' }, { 'a', 'z' }, KRANGE()
};
static const struct krange re_word[] = {
	{ '0', '9' }, { 'A', 'Z' }, { '_', '_' }, { 'a', 'z' }, KRANGE()
};
static const struct krange re_space[] = { { ' ', ' ' },
					  { '\t', '\r' },
					  KRANGE() };
static const struct krange re_blank[] = { { '\t', '\t' },
					  { ' ', ' ' },
					  KRANGE() };
static const struct krange re_cntrl[] = { { 0, 31 }, { 127, 127 }, KRANGE() };
static const struct krange re_graph[] = { { '!', '~' }, KRANGE() };
static const struct krange re_print[] = { { ' ', '~' }, KRANGE() };
static const struct krange re_punct[] = {
	{ '!', '/' }, { ':', '@' }, { '[', '`' }, { '{', '~' }, KRANGE()
};
static const struct krange re_xdigit[] = {
	{ '0', '9' }, { 'A', 'F' }, { 'a', 'f' }, KRANGE()
};

static void re_fill(kbits bits, const struct krange *ranges)
{
	for (; ranges->low != 0xFF || ranges->high != 0xFF; ranges++) {
		kbits_fill(bits, ranges->low, ranges->high);
	}
}

static void re_negate(kbits bits)
{
	kbits_not(bits);
	bits[0] &= (uint8_t)~1U;
}

struct re_class_row {
	const char *name;
	uint8_t length;
	const struct krange *ranges;
};
static const struct re_class_row re_classes[] = {
	{ "alnum", 5, re_alnum },  { "alpha", 5, re_alpha },
	{ "blank", 5, re_blank },  { "cntrl", 5, re_cntrl },
	{ "digit", 5, re_digits }, { "graph", 5, re_graph },
	{ "lower", 5, re_lower },  { "print", 5, re_print },
	{ "punct", 5, re_punct },  { "space", 5, re_space },
	{ "upper", 5, re_upper },  { "xdigit", 6, re_xdigit },
};

static bool re_class_posix_name(kbits bits, const char *name, size_t length)
{
	for (size_t row = 0; row < kcount(re_classes); row++) {
		if (re_classes[row].length == length &&
		    memcmp(name, re_classes[row].name, length) == 0) {
			re_fill(bits, re_classes[row].ranges);
			return true;
		}
	}
	return false;
}

static bool re_class_shorthand(unsigned char ch, kbits bits, bool fold)
{
	static const struct {
		const struct krange *ranges;
		unsigned char letter;
		bool negate;
	} rows[] = {
		{ re_digits, 'd', false }, { re_word, 'w', false },
		{ re_space, 's', false },  { re_digits, 'D', true },
		{ re_word, 'W', true },	   { re_space, 'S', true },
	};

	kbits_clear(bits);
	for (size_t row = 0; row < kcount(rows); row++) {
		if (rows[row].letter != ch) {
			continue;
		}
		re_fill(bits, rows[row].ranges);
		if (fold) {
			kbits_fold_case(bits);
		}
		if (rows[row].negate) {
			re_negate(bits);
		}
		return true;
	}
	return false;
}

static bool re_posix_class(struct re_parser *p, kbits bitmap)
{
	if (!re_take(p, ':')) {
		return false;
	}
	const size_t start = p->cursor;
	while (p->cursor < p->length && p->pattern[p->cursor] != ':') {
		p->cursor++;
	}
	if (p->cursor + 1 >= p->length || p->pattern[p->cursor] != ':' ||
	    p->pattern[p->cursor + 1] != ']') {
		return false;
	}
	const size_t name_length = p->cursor - start;
	if (!re_class_posix_name(bitmap, p->pattern + start, name_length)) {
		return false;
	}
	p->cursor += 2;
	return true;
}

static int re_new_class(struct re_parser *p, const kbits bitmap);

static int re_parse_class(struct re_parser *p)
{
	if (p->class_count >= KERNEL_EXCLUSION_MAX_CLASSES) {
		return -1;
	}
	kbits bitmap = { 0 };
	const bool negate = re_take(p, '^');
	bool first = true;
	while (first || !re_peek(p, ']')) {
		if (p->cursor >= p->length) {
			return -1;
		}
		first = false;
		int ch = (uint8_t)p->pattern[p->cursor++];
		kbits shorthand;
		if (ch == '\\' && p->cursor < p->length) {
			const unsigned char escaped =
				(unsigned char)p->pattern[p->cursor++];
			if (re_class_shorthand(escaped, shorthand,
					       p->case_insensitive)) {
				kbits_or(bitmap, shorthand);
				continue;
			}
			ch = re_escape_value((char)escaped);
			if (ch < 0) {
				return -1;
			}
		}
		if (ch == '[' && re_peek(p, ':')) {
			if (!re_posix_class(p, bitmap)) {
				return -1;
			}
			continue;
		}
		if (re_peek(p, '-') && p->cursor + 1 < p->length &&
		    p->pattern[p->cursor + 1] != ']') {
			p->cursor++;
			int high = (uint8_t)p->pattern[p->cursor++];
			if (high == '\\' && p->cursor < p->length) {
				high = re_escape_value(p->pattern[p->cursor++]);
				if (high < 0) {
					return -1;
				}
			}
			if (high < ch) {
				return -1;
			}
			kbits_fill(bitmap, (unsigned)ch, (unsigned)high);
		} else {
			kbits_add(bitmap, (unsigned)ch);
		}
	}
	if (!re_take(p, ']')) {
		return -1;
	}
	if (p->case_insensitive) {
		kbits_fold_case(bitmap);
	}
	if (negate) {
		re_negate(bitmap);
	}
	return re_new_class(p, bitmap);
}

static uint16_t re_parse_alternation(struct re_parser *p);

static int re_new_class(struct re_parser *p, const kbits bitmap)
{
	if (p->class_count >= KERNEL_EXCLUSION_MAX_CLASSES) {
		return -1;
	}
	const int index = (int)p->class_count;
	memcpy(p->classes[index], bitmap, 32);
	p->class_count++;
	return index;
}

static uint16_t re_parse_atom(struct re_parser *p)
{
	if (re_take(p, '(')) {
		if (re_take(p, '?') && !re_take(p, ':')) {
			return UINT16_MAX;
		}
		const uint16_t inner = re_parse_alternation(p);
		if (inner == UINT16_MAX || !re_take(p, ')')) {
			return UINT16_MAX;
		}
		return inner;
	}
	if (re_take(p, '[')) {
		const int class_index = re_parse_class(p);
		if (class_index < 0) {
			return UINT16_MAX;
		}
		return re_ast_leaf(p, KN_CLASS, 0, (uint8_t)class_index);
	}
	if (re_take(p, '.')) {
		return re_ast_leaf(p, KN_ANY, 0, 0);
	}
	if (re_take(p, '^')) {
		return re_ast_leaf(p, KN_ASSERT_BEGIN, 0, 0);
	}
	if (re_take(p, '$')) {
		return re_ast_leaf(p, KN_ASSERT_END, 0, 0);
	}
	if (re_take(p, '\\')) {
		if (p->cursor >= p->length) {
			return UINT16_MAX;
		}
		const unsigned char escaped =
			(unsigned char)p->pattern[p->cursor++];
		kbits shorthand;
		if (re_class_shorthand(escaped, shorthand,
				       p->case_insensitive)) {
			const int class_index = re_new_class(p, shorthand);
			if (class_index < 0) {
				return UINT16_MAX;
			}
			return re_ast_leaf(p, KN_CLASS, 0,
					   (uint8_t)class_index);
		}
		const int escaped_value = re_escape_value((char)escaped);
		if (escaped_value < 0) {
			return UINT16_MAX;
		}
		const uint8_t literal = (uint8_t)escaped_value;
		return re_ast_leaf(p, KN_CHAR,
				   re_fold(literal, p->case_insensitive), 0);
	}
	if (p->cursor >= p->length) {
		return UINT16_MAX;
	}
	const char ch = p->pattern[p->cursor++];
	if (ch == '*' || ch == '+' || ch == '?' || ch == '|' || ch == ')' ||
	    ch == '[' || ch == '{' || ch == '}') {
		return UINT16_MAX;
	}
	return re_ast_leaf(p, KN_CHAR,
			   re_fold((uint8_t)ch, p->case_insensitive), 0);
}

static uint16_t re_ast_empty(struct re_parser *p)
{
	return re_ast_node(p, KN_EMPTY, 0, 0, UINT16_MAX, UINT16_MAX);
}

static uint16_t re_ast_clone(struct re_parser *p, uint16_t root)
{
	if (root == UINT16_MAX) {
		return UINT16_MAX;
	}
	const struct re_ast source = p->ast[root];
	const uint16_t left = re_ast_clone(p, source.a);
	const uint16_t right = re_ast_clone(p, source.b);
	if ((source.a != UINT16_MAX && left == UINT16_MAX) ||
	    (source.b != UINT16_MAX && right == UINT16_MAX)) {
		return UINT16_MAX;
	}
	return re_ast_node(p, source.op, source.ch, source.class_index, left,
			   right);
}

static uint16_t re_ast_sequence(struct re_parser *p, uint16_t left,
				uint16_t right)
{
	return re_ast_node(p, KN_CAT, 0, 0, left, right);
}

static bool re_parse_count(struct re_parser *p, unsigned *out)
{
	const size_t start = p->cursor;
	unsigned value = 0;
	while (p->cursor < p->length && p->pattern[p->cursor] >= '0' &&
	       p->pattern[p->cursor] <= '9') {
		value = (value * 10U) + (unsigned)(p->pattern[p->cursor] - '0');
		if (value > RE_REPEAT_LIMIT) {
			return false;
		}
		p->cursor++;
	}
	*out = value;
	return p->cursor > start;
}

static uint16_t re_parse_repeat(struct re_parser *p, uint16_t atom)
{
	p->cursor++;
	unsigned low = 0;
	if (!re_parse_count(p, &low)) {
		return UINT16_MAX;
	}
	unsigned high = low;
	bool unbounded = false;
	if (re_take(p, ',')) {
		if (!re_peek(p, '}')) {
			if (!re_parse_count(p, &high) || high < low) {
				return UINT16_MAX;
			}
		} else {
			unbounded = true;
		}
	}
	if (!re_take(p, '}')) {
		return UINT16_MAX;
	}
	uint16_t result = re_ast_empty(p);
	for (unsigned index = 0; index < low; index++) {
		result = re_ast_sequence(p, result, re_ast_clone(p, atom));
	}
	if (unbounded) {
		result = re_ast_sequence(p, result,
					 re_ast_node(p, KN_STAR, 0, 0,
						     re_ast_clone(p, atom),
						     UINT16_MAX));
	} else {
		for (unsigned index = low; index < high; index++) {
			result = re_ast_sequence(
				p, result,
				re_ast_node(p, KN_QUEST, 0, 0,
					    re_ast_clone(p, atom), UINT16_MAX));
		}
	}
	return result;
}

static uint16_t re_parse_piece(struct re_parser *p)
{
	uint16_t atom = re_parse_atom(p);
	if (atom == UINT16_MAX) {
		return UINT16_MAX;
	}
	for (;;) {
		if (re_take(p, '*')) {
			atom = re_ast_node(p, KN_STAR, 0, 0, atom, UINT16_MAX);
		} else if (re_take(p, '+')) {
			atom = re_ast_node(p, KN_PLUS, 0, 0, atom, UINT16_MAX);
		} else if (re_take(p, '?')) {
			atom = re_ast_node(p, KN_QUEST, 0, 0, atom, UINT16_MAX);
		} else if (re_peek(p, '{')) {
			atom = re_parse_repeat(p, atom);
		} else {
			return atom;
		}
		if (atom == UINT16_MAX) {
			return UINT16_MAX;
		}
		(void)re_take(p, '?');
	}
}

static uint16_t re_parse_concat(struct re_parser *p)
{
	uint16_t head = UINT16_MAX;
	while (p->cursor < p->length && p->pattern[p->cursor] != '|' &&
	       p->pattern[p->cursor] != ')') {
		const uint16_t piece = re_parse_piece(p);
		if (piece == UINT16_MAX) {
			return UINT16_MAX;
		}
		head = head == UINT16_MAX ?
			       piece :
			       re_ast_node(p, KN_CAT, 0, 0, head, piece);
		if (head == UINT16_MAX) {
			return UINT16_MAX;
		}
	}
	return head;
}

static uint16_t re_parse_alternation(struct re_parser *p)
{
	uint16_t head = re_parse_concat(p);
	if (head == UINT16_MAX) {
		return UINT16_MAX;
	}
	while (re_take(p, '|')) {
		const uint16_t next = re_parse_concat(p);
		if (next == UINT16_MAX) {
			return UINT16_MAX;
		}
		head = re_ast_node(p, KN_ALT, 0, 0, head, next);
		if (head == UINT16_MAX) {
			return UINT16_MAX;
		}
	}
	return head;
}

struct re_fragment {
	uint16_t start;
	uint16_t outs;
};

struct re_assembler {
	struct kernel_exclusion_program *program;
	uint16_t patch_next[KERNEL_EXCLUSION_MAX_NODES * 2];
	bool overflow;
};

static uint16_t re_new_node(struct re_assembler *a, uint8_t op, uint8_t ch,
			    const uint8_t *bitmap)
{
	if (a->program->count >= KERNEL_EXCLUSION_MAX_NODES) {
		a->overflow = true;
		return 0;
	}
	const uint16_t index = a->program->count++;
	struct kernel_exclusion_node *node = &a->program->nodes[index];
	node->op = op;
	node->ch = ch;
	node->out = UINT16_MAX;
	node->out1 = UINT16_MAX;
	if (bitmap != NULL) {
		memcpy(node->class_bitmap, bitmap, 32);
	}
	return index;
}

static uint16_t re_list1(struct re_assembler *a, uint16_t node, uint8_t which)
{
	const uint16_t slot = (uint16_t)((node * 2) + which);
	a->patch_next[slot] = UINT16_MAX;
	return slot;
}

static uint16_t re_append(struct re_assembler *a, uint16_t first,
			  uint16_t second)
{
	if (first == UINT16_MAX) {
		return second;
	}
	uint16_t tail = first;
	while (a->patch_next[tail] != UINT16_MAX) {
		tail = a->patch_next[tail];
	}
	a->patch_next[tail] = second;
	return first;
}

static void re_patch(struct re_assembler *a, uint16_t list, uint16_t target)
{
	while (list != UINT16_MAX) {
		const uint16_t next = a->patch_next[list];
		const uint16_t node = (uint16_t)(list >> 1);
		const uint8_t which = (uint8_t)(list & 1);
		if (which == 0) {
			a->program->nodes[node].out = target;
		} else {
			a->program->nodes[node].out1 = target;
		}
		list = next;
	}
}
static struct re_fragment re_emit(struct re_assembler *a,
				  const struct re_parser *p, uint16_t ast);

static struct re_fragment re_emit_atom(struct re_assembler *a,
				       const struct re_parser *p,
				       const struct re_ast *node)
{
	const uint8_t *bitmap =
		node->op == KN_CLASS ? p->classes[node->class_index] : NULL;
	const uint8_t op = node->op == KN_EMPTY ? KN_NOP : node->op;
	const uint16_t index = re_new_node(a, op, node->ch, bitmap);
	return (struct re_fragment){ index, re_list1(a, index, 0) };
}

static struct re_fragment re_emit(struct re_assembler *a,
				  const struct re_parser *p, uint16_t ast)
{
	const struct re_ast *node = &p->ast[ast];
	if (node->op <= KN_ASSERT_END || node->op == KN_EMPTY) {
		return re_emit_atom(a, p, node);
	}
	switch (node->op) {
	case KN_CAT: {
		const struct re_fragment left = re_emit(a, p, node->a);
		const struct re_fragment right = re_emit(a, p, node->b);
		re_patch(a, left.outs, right.start);
		return (struct re_fragment){ left.start, right.outs };
	}
	case KN_ALT: {
		const struct re_fragment first = re_emit(a, p, node->a);
		const struct re_fragment second = re_emit(a, p, node->b);
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, NULL);
		a->program->nodes[split].out = first.start;
		a->program->nodes[split].out1 = second.start;
		return (struct re_fragment){ split, re_append(a, first.outs,
							      second.outs) };
	}
	case KN_STAR:
	case KN_PLUS: {
		const struct re_fragment body = re_emit(a, p, node->a);
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, NULL);
		re_patch(a, body.outs, split);
		a->program->nodes[split].out = body.start;
		return (struct re_fragment){ node->op == KN_STAR ? split :
								   body.start,
					     re_list1(a, split, 1) };
	}
	default: {
		const struct re_fragment body = re_emit(a, p, node->a);
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, NULL);
		a->program->nodes[split].out = body.start;
		return (struct re_fragment){
			split, re_append(a, re_list1(a, split, 1), body.outs)
		};
	}
	}
}

kernel_status kexclusion_compile(kernel_slice pattern, bool case_insensitive,
				 struct kernel_exclusion_program *program)
{
	const char *bytes = (const char *)(const void *)pattern.ptr;
	const size_t pattern_length = pattern.len;
	if ((bytes == NULL && pattern_length > 0) || program == NULL) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (pattern_length == 0) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	struct re_parser parser = {
		.pattern = bytes,
		.length = pattern_length,
		.case_insensitive = case_insensitive,
	};
	const uint16_t root = re_parse_alternation(&parser);
	if (root == UINT16_MAX || parser.cursor != parser.length) {
		return parser.overflow ? KERNEL_STATUS_INSUFFICIENT_CAPACITY :
					 KERNEL_STATUS_INVALID_DATA;
	}
	memset(program, 0, sizeof(*program));
	program->case_insensitive = case_insensitive ? 1 : 0;
	struct re_assembler assembler = { .program = program };
	const struct re_fragment top = re_emit(&assembler, &parser, root);
	if (assembler.overflow) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	const uint16_t match = re_new_node(&assembler, KN_MATCH, 0, NULL);
	if (assembler.overflow) {
		return KERNEL_STATUS_INSUFFICIENT_CAPACITY;
	}
	re_patch(&assembler, top.outs, match);
	program->start = top.start;
	{
		uint16_t cursor = program->start;
		size_t length = 0;
		while (cursor < program->count) {
			const struct kernel_exclusion_node *node =
				&program->nodes[cursor];
			if (node->op == KN_CHAR) {
				if (length == KERNEL_EXCLUSION_MAX_PATTERN) {
					break;
				}
				program->literal_bytes[length++] = node->ch;
				cursor = node->out;
				continue;
			}
			if (node->op == KN_MATCH && length > 0) {
				program->literal = 1;
				program->literal_length = (uint16_t)length;
			}
			break;
		}
	}
	return KERNEL_STATUS_OK;
}

kernel_status
kernel_exclusion_compile_regex(kernel_slice pattern, bool case_insensitive,
			       struct kernel_exclusion_program *program)
{
	if (pattern.len > KERNEL_EXCLUSION_MAX_PATTERN) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	return kexclusion_compile(pattern, case_insensitive, program);
}
