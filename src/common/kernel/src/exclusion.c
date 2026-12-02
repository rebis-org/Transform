#include <string.h>
#include "text.h"

#include "bytes.h"

#if defined(__OPTIMIZE__) || defined(_MSC_VER)
#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#define KERNEL_LITERAL_NEON 1
#elif defined(__SSE2__) || defined(_M_X64)
#include <emmintrin.h>
#define KERNEL_LITERAL_SSE2 1
#endif
#endif

typedef uint8_t kbits[32];

static inline void kbits_add(kbits bits, unsigned value)
{
	bits[(value >> 3) & 31U] |= (uint8_t)(1U << (value & 7U));
}

static inline bool kbits_has(const kbits bits, unsigned value)
{
	return (bits[(value >> 3) & 31U] & (uint8_t)(1U << (value & 7U))) != 0;
}

static inline void kbits_fill(kbits bits, unsigned low, unsigned high)
{
	for (unsigned value = low; value <= high; value++) {
		kbits_add(bits, value);
	}
}

static inline void kbits_clear(kbits bits)
{
	memset(bits, 0, sizeof(kbits));
}

static inline void kbits_or(kbits bits, const kbits other)
{
	for (size_t index = 0; index < sizeof(kbits); index++) {
		bits[index] |= other[index];
	}
}

static inline void kbits_not(kbits bits)
{
	for (size_t index = 0; index < sizeof(kbits); index++) {
		bits[index] = (uint8_t)~bits[index];
	}
}

static inline void kbits_fold_case(kbits bits)
{
	for (unsigned letter = 'A'; letter <= 'Z'; letter++) {
		if (kbits_has(bits, letter)) {
			kbits_add(bits, letter + ('a' - 'A'));
		}
	}
}

enum kk_node {
	KN_CHAR = 0,
	KN_ANY,
	KN_CLASS,
	KN_ASSERT_BEGIN,
	KN_ASSERT_END,
	KN_SPLIT,
	KN_MATCH,
	KN_NOP,
	KN_CAT,
	KN_ALT,
	KN_STAR,
	KN_PLUS,
	KN_QUEST,
	KN_EMPTY,
};

#define RE_REPEAT_LIMIT 255U

KINLINE uint8_t re_fold(uint8_t byte, bool fold)
{
	return fold ? kascii_lower(byte) : byte;
}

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
	if (bitmap != nullptr) {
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
		node->op == KN_CLASS ? p->classes[node->class_index] : nullptr;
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
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, nullptr);
		a->program->nodes[split].out = first.start;
		a->program->nodes[split].out1 = second.start;
		return (struct re_fragment){ split, re_append(a, first.outs,
							      second.outs) };
	}
	case KN_STAR:
	case KN_PLUS: {
		const struct re_fragment body = re_emit(a, p, node->a);
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, nullptr);
		re_patch(a, body.outs, split);
		a->program->nodes[split].out = body.start;
		return (struct re_fragment){ node->op == KN_STAR ? split :
								   body.start,
					     re_list1(a, split, 1) };
	}
	default: {
		const struct re_fragment body = re_emit(a, p, node->a);
		const uint16_t split = re_new_node(a, KN_SPLIT, 0, nullptr);
		a->program->nodes[split].out = body.start;
		return (struct re_fragment){
			split, re_append(a, re_list1(a, split, 1), body.outs)
		};
	}
	}
}

static bool re_required_chain(const struct kernel_exclusion_program *program,
			      const uint16_t *chain, size_t length)
{
	bool on_chain[KERNEL_EXCLUSION_MAX_NODES] = { false };
	for (size_t index = 0; index < length; index++) {
		on_chain[chain[index]] = true;
	}
	uint16_t pending[KERNEL_EXCLUSION_MAX_NODES];
	size_t pending_count = 0;
	bool seen[KERNEL_EXCLUSION_MAX_NODES] = { false };
	pending[pending_count++] = program->start;
	seen[program->start] = true;
	while (pending_count > 0) {
		const uint16_t state = pending[--pending_count];
		const struct kernel_exclusion_node *node =
			&program->nodes[state];
		if (node->op == KN_MATCH) {
			return false;
		}
		if (on_chain[state]) {
			continue;
		}
		const uint16_t outs[2] = { node->out, node->out1 };
		for (size_t side = 0; side < 2; side++) {
			if (outs[side] != UINT16_MAX &&
			    outs[side] < KERNEL_EXCLUSION_MAX_NODES &&
			    !seen[outs[side]]) {
				seen[outs[side]] = true;
				pending[pending_count++] = outs[side];
			}
		}
	}
	return true;
}

static size_t
re_required_substring(const struct kernel_exclusion_program *program,
		      uint8_t *out_bytes, size_t out_capacity)
{
	uint16_t indegree[KERNEL_EXCLUSION_MAX_NODES];
	bool char_predecessor[KERNEL_EXCLUSION_MAX_NODES];
	memset(indegree, 0, program->count * sizeof(indegree[0]));
	memset(char_predecessor, 0,
	       program->count * sizeof(char_predecessor[0]));
	for (size_t index = 0; index < program->count; index++) {
		const struct kernel_exclusion_node *node =
			&program->nodes[index];
		const uint16_t outs[2] = { node->out, node->out1 };
		for (size_t side = 0; side < 2; side++) {
			if (outs[side] != UINT16_MAX &&
			    outs[side] < program->count) {
				indegree[outs[side]]++;
				char_predecessor[outs[side]] = node->op ==
							       KN_CHAR;
			}
		}
	}
	size_t best_length = 0;
	for (size_t index = 0; index < program->count; index++) {
		const struct kernel_exclusion_node *node =
			&program->nodes[index];
		if (node->op != KN_CHAR ||
		    (indegree[index] == 1 && char_predecessor[index])) {
			continue;
		}
		uint16_t chain[KERNEL_EXCLUSION_MAX_NODES];
		size_t length = 0;
		uint16_t cursor = (uint16_t)index;
		while (cursor < program->count &&
		       program->nodes[cursor].op == KN_CHAR) {
			if (length == out_capacity) {
				length = 0;
				break;
			}
			chain[length++] = cursor;
			const uint16_t next = program->nodes[cursor].out;
			if (next >= program->count ||
			    program->nodes[next].op != KN_CHAR ||
			    indegree[next] != 1) {
				break;
			}
			cursor = next;
		}
		if (length > best_length &&
		    re_required_chain(program, chain, length)) {
			best_length = length;
			for (size_t step = 0; step < length; step++) {
				out_bytes[step] =
					program->nodes[chain[step]].ch;
			}
		}
	}
	return best_length;
}

static kernel_status
kexclusion_compile(kernel_slice pattern, bool case_insensitive,
		   struct kernel_exclusion_program *program)
{
	const char *bytes = (const char *)(const void *)pattern.ptr;
	const size_t pattern_length = pattern.len;
	if ((bytes == nullptr && pattern_length > 0) || program == nullptr) {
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
		return parser.overflow ? KERNEL_STATUS_RESOURCE_LIMIT :
					 KERNEL_STATUS_INVALID_DATA;
	}
	memset(program, 0, sizeof(*program));
	program->case_insensitive = case_insensitive;
	struct re_assembler assembler = { .program = program };
	const struct re_fragment top = re_emit(&assembler, &parser, root);
	if (assembler.overflow) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}
	const uint16_t match = re_new_node(&assembler, KN_MATCH, 0, nullptr);
	if (assembler.overflow) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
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
				program->literal = true;
				program->literal_length = (uint16_t)length;
			}
			break;
		}
	}
	if (program->literal) {
		memcpy(program->required_bytes, program->literal_bytes,
		       program->literal_length);
		program->required_length = program->literal_length;
	} else {
		program->required_length = (uint16_t)re_required_substring(
			program, program->required_bytes,
			sizeof(program->required_bytes));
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

static void glob_ch(kernel_out *sink, char ch)
{
	if (sink->ptr != nullptr && sink->used < sink->capacity) {
		((uint8_t *)sink->ptr)[sink->used] = (uint8_t)ch;
	}
	sink->used = sink->used > SIZE_MAX - 1 ? SIZE_MAX : sink->used + 1;
}

static void glob_put_literal(kernel_out *sink, char ch)
{
	switch (ch) {
	case '.':
	case '+':
	case '*':
	case '?':
	case '(':
	case ')':
	case '|':
	case '{':
	case '}':
	case '^':
	case '$':
	case '[':
	case ']':
	case '\\':
		glob_ch(sink, '\\');
		break;
	default:
		break;
	}
	glob_ch(sink, ch);
}

static bool glob_emit_class(kernel_out *sink, const char *pattern,
			    size_t length, size_t *cursor)
{
	size_t index = *cursor + 1;
	bool negated = false;
	if (index < length &&
	    (pattern[index] == '!' || pattern[index] == '^')) {
		negated = true;
		index++;
	}
	glob_ch(sink, '[');
	if (negated) {
		glob_ch(sink, '^');
		glob_ch(sink, '/');
	}
	bool first = true;
	while (index < length) {
		const char ch = pattern[index];
		if (ch == ']' && !first) {
			glob_ch(sink, ']');
			*cursor = index + 1;
			return true;
		}
		const bool leading = first;
		first = false;
		if (ch == '\\' && index + 1 < length) {
			glob_ch(sink, '\\');
			glob_ch(sink, pattern[index + 1]);
			index += 2;
			continue;
		}
		if (ch == '[' && index + 1 < length &&
		    pattern[index + 1] == ':') {
			size_t scan = index + 2;
			while (scan + 1 < length &&
			       !(pattern[scan] == ':' &&
				 pattern[scan + 1] == ']')) {
				scan++;
			}
			if (scan + 1 < length) {
				for (size_t copy = index; copy <= scan + 1;
				     copy++) {
					glob_ch(sink, pattern[copy]);
				}
				index = scan + 2;
				continue;
			}
		}

		if (leading && (ch == ']' || ch == '-')) {
			glob_ch(sink, '\\');
		}
		glob_ch(sink, ch);
		index++;
	}
	return false;
}

static bool glob_emit_body(kernel_out *sink, const char *pattern, size_t length,
			   size_t index)
{
	while (index < length) {
		const char ch = pattern[index];
		switch (ch) {
		case '\\':
			if (index + 1 >= length) {
				return false;
			}
			glob_put_literal(sink, pattern[index + 1]);
			index += 2;
			break;
		case '*': {
			size_t stars = 0;
			while (index + stars < length &&
			       pattern[index + stars] == '*') {
				stars++;
			}
			const bool component_start =
				(index == 0 || pattern[index - 1] == '/') != 0;
			const size_t after = index + stars;
			const bool component_end =
				(after >= length || pattern[after] == '/') != 0;
			if (stars >= 2 && component_start && component_end) {
				if (after < length) {
					kernel_out_text(sink, "(.*/)?");
					index = after + 1;
				} else {
					kernel_out_text(sink, ".*");
					index = after;
				}
			} else {
				kernel_out_text(sink, "[^/]*");
				index = after;
			}
			break;
		}
		case '?':
			kernel_out_text(sink, "[^/]");
			index++;
			break;
		case '[':
			if (!glob_emit_class(sink, pattern, length, &index)) {
				return false;
			}
			break;
		default:
			glob_put_literal(sink, ch);
			index++;
			break;
		}
	}
	return true;
}

static bool glob_shape(const char *pattern, size_t pattern_length,
		       size_t *out_body_length, size_t *out_start,
		       bool *out_anchored)
{
	size_t body_length = pattern_length;
	if (pattern_length == 0) {
		return false;
	}
	if (pattern[body_length - 1] == '/') {
		body_length--;
	}
	size_t start = 0;
	bool anchored = false;
	if (start < body_length && pattern[start] == '/') {
		anchored = true;
		start++;
	}
	for (size_t scan = start; scan < body_length; scan++) {
		if (pattern[scan] == '\\') {
			scan++;
			continue;
		}
		if (pattern[scan] == '/') {
			anchored = true;
			break;
		}
	}
	if (start >= body_length) {
		return false;
	}
	*out_body_length = body_length;
	*out_start = start;
	*out_anchored = anchored;
	return true;
}

static kernel_status glob_source(const char *pattern, size_t pattern_length,
				 kernel_out *sink)
{
	if ((pattern == nullptr && pattern_length > 0) || sink == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (pattern_length > KERNEL_EXCLUSION_MAX_PATTERN) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	size_t body_length = 0;
	size_t start = 0;
	bool anchored = false;
	if (!glob_shape(pattern, pattern_length, &body_length, &start,
			&anchored)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	kernel_out_text(sink, anchored ? "^" : "(^|/)");
	if (!glob_emit_body(sink, pattern, body_length, start)) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	kernel_out_text(sink, "(/.*)?$");
	return kernel_out_status(sink);
}

#define KGLOB_SOURCE_BYTES ((KERNEL_EXCLUSION_MAX_PATTERN * 8) + 16)

kernel_status kernel_exclusion_compile_glob(kernel_slice pattern,
					    bool case_insensitive,
					    kernel_exclusion_program *program)
{
	if (program == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint8_t source[KGLOB_SOURCE_BYTES];
	kernel_out sink = { source, sizeof(source), 0 };
	const kernel_status status = glob_source(
		(const char *)(const void *)pattern.ptr, pattern.len, &sink);
	if (status == KERNEL_STATUS_INSUFFICIENT_CAPACITY) {
		return KERNEL_STATUS_INVALID_DATA;
	}
	if (status != KERNEL_STATUS_OK) {
		return status;
	}
	const kernel_status compile_status = kexclusion_compile(
		(kernel_slice){ source, sink.used }, case_insensitive, program);
	if (compile_status != KERNEL_STATUS_OK) {
		return compile_status;
	}
	for (uint16_t index = 0; index < program->count; index++) {
		uint8_t *bitmap = program->nodes[index].class_bitmap;
		bitmap['/' >> 3] &= (uint8_t)~(1U << ('/' & 7));
	}
	return compile_status;
}

static inline void re_push(uint16_t *pending, size_t *pending_count,
			   uint32_t *stamps, uint16_t index, uint32_t stamp)
{
	if (stamps[index] != stamp) {
		stamps[index] = stamp;
		pending[(*pending_count)++] = index;
	}
}

static inline void re_merge_states(uint16_t *list, size_t *count,
				   const uint16_t *cached, size_t cached_count,
				   uint32_t *stamps, uint32_t stamp)
{
	for (size_t index = 0; index < cached_count; index++) {
		const uint16_t state = cached[index];
		if (stamps[state] != stamp) {
			stamps[state] = stamp;
			list[(*count)++] = state;
		}
	}
}

static inline void re_add_state(const struct kernel_exclusion_program *prog,
				uint16_t *list, size_t *count, uint16_t index,
				size_t position, bool at_end, uint32_t *stamps,
				uint32_t stamp)
{
	uint16_t pending[KERNEL_EXCLUSION_MAX_NODES];
	size_t pending_count = 0;
	re_push(pending, &pending_count, stamps, index, stamp);
	for (size_t scanned = 0; scanned < pending_count; scanned++) {
		const uint16_t state = pending[scanned];
		const struct kernel_exclusion_node *node = &prog->nodes[state];
		if (node->op == KN_SPLIT) {
			re_push(pending, &pending_count, stamps, node->out,
				stamp);
			re_push(pending, &pending_count, stamps, node->out1,
				stamp);
		} else if (node->op == KN_ASSERT_BEGIN) {
			if (position == 0) {
				re_push(pending, &pending_count, stamps,
					node->out, stamp);
			}
		} else if (node->op == KN_ASSERT_END) {
			if (at_end) {
				re_push(pending, &pending_count, stamps,
					node->out, stamp);
			}
		} else if (node->op == KN_NOP) {
			re_push(pending, &pending_count, stamps, node->out,
				stamp);
		} else {
			list[(*count)++] = state;
		}
	}
}

static const char *re_next_start(const char *text, size_t offset, size_t length,
				 bool fold, const kbits start_bytes,
				 bool start_any)
{
	if (start_any) {
		return offset < length ? text + offset : nullptr;
	}
	for (size_t index = offset; index < length; index++) {
		const uint8_t ch = re_fold((uint8_t)text[index], fold);
		if (kbits_has(start_bytes, ch)) {
			return text + index;
		}
	}
	return nullptr;
}

static inline bool kliteral_equal(const uint8_t *text, const uint8_t *literal,
				  size_t length)
{
	for (size_t index = 0; index < length; index++) {
		if (re_fold(text[index], true) != literal[index]) {
			return false;
		}
	}
	return true;
}

#ifdef KERNEL_LITERAL_NEON
static inline uint8x16_t kneon_block(const uint8_t *block, bool fold,
				     uint8x16_t lower_add, uint8x16_t upper_low,
				     uint8x16_t upper_high)
{
	const uint8x16_t bytes = vld1q_u8(block);
	if (!fold) {
		return bytes;
	}
	const uint8x16_t upper = vandq_u8(vcgeq_u8(bytes, upper_low),
					  vcleq_u8(bytes, upper_high));
	return vbslq_u8(upper, vaddq_u8(bytes, lower_add), bytes);
}

static inline size_t kneon_find(uint8x16_t equal)
{
	uint8_t lanes[16];
	vst1q_u8(lanes, equal);
	for (size_t lane = 0; lane < 16; lane++) {
		if (lanes[lane] != 0) {
			return lane;
		}
	}
	return 16;
}
#elif defined(KERNEL_LITERAL_SSE2)
static inline unsigned int ksse2_mask(const uint8_t *block, bool fold,
				      __m128i target, __m128i lower_add,
				      __m128i upper_low, __m128i upper_high)
{
	__m128i bytes;
	memcpy(&bytes, block, 16);
	if (fold) {
		const __m128i upper =
			_mm_and_si128(_mm_cmpgt_epi8(bytes, upper_low),
				      _mm_cmplt_epi8(bytes, upper_high));
		bytes = _mm_or_si128(bytes, _mm_and_si128(upper, lower_add));
	}
	return (unsigned int)_mm_movemask_epi8(_mm_cmpeq_epi8(bytes, target));
}

static inline size_t ksse2_lane(unsigned int mask)
{
	for (size_t lane = 0; lane < 16; lane++) {
		if ((mask & (1u << lane)) != 0) {
			return lane;
		}
	}
	return 16;
}
#endif

#if defined(KERNEL_LITERAL_NEON) || defined(KERNEL_LITERAL_SSE2)
static inline size_t kscan_first(const uint8_t *text, size_t length,
				 uint8_t needle, bool fold)
{
#if defined(KERNEL_LITERAL_NEON)
	const uint8x16_t target = vdupq_n_u8(needle);
	const uint8x16_t lower_add = vdupq_n_u8((uint8_t)('a' - 'A'));
	const uint8x16_t upper_low = vdupq_n_u8((uint8_t)'A');
	const uint8_t upper_high_bytes = (uint8_t)'Z';
	const uint8x16_t upper_high = vdupq_n_u8(upper_high_bytes);
	size_t index = 0;
	for (; index + 64 <= length; index += 64) {
		const uint8x16_t equal0 =
			vceqq_u8(kneon_block(text + index, fold, lower_add,
					     upper_low, upper_high),
				 target);
		const uint8x16_t equal1 =
			vceqq_u8(kneon_block(text + index + 16, fold, lower_add,
					     upper_low, upper_high),
				 target);
		const uint8x16_t equal2 =
			vceqq_u8(kneon_block(text + index + 32, fold, lower_add,
					     upper_low, upper_high),
				 target);
		const uint8x16_t equal3 =
			vceqq_u8(kneon_block(text + index + 48, fold, lower_add,
					     upper_low, upper_high),
				 target);
		const uint8x16_t combined = vorrq_u8(vorrq_u8(equal0, equal1),
						     vorrq_u8(equal2, equal3));
		const uint64x2_t bits = vreinterpretq_u64_u8(combined);
		if ((vgetq_lane_u64(bits, 0) | vgetq_lane_u64(bits, 1)) == 0) {
			continue;
		}
		const uint8x16_t equals[4] = { equal0, equal1, equal2, equal3 };
		for (size_t block = 0; block < 4; block++) {
			const size_t lane = kneon_find(equals[block]);
			if (lane < 16) {
				return index + (block * 16) + lane;
			}
		}
	}
	for (; index + 16 <= length; index += 16) {
		const size_t lane = kneon_find(
			vceqq_u8(kneon_block(text + index, fold, lower_add,
					     upper_low, upper_high),
				 target));
		if (lane < 16) {
			return index + lane;
		}
	}
#elif defined(KERNEL_LITERAL_SSE2)
	const __m128i target = _mm_set1_epi8((char)needle);
	const __m128i lower_add = _mm_set1_epi8((char)('a' - 'A'));
	const __m128i upper_low = _mm_set1_epi8((char)('A' - 1));
	const __m128i upper_high = _mm_set1_epi8((char)('Z' + 1));
	size_t index = 0;
	for (; index + 64 <= length; index += 64) {
		const unsigned int masks[4] = {
			ksse2_mask(text + index, fold, target, lower_add,
				   upper_low, upper_high),
			ksse2_mask(text + index + 16, fold, target, lower_add,
				   upper_low, upper_high),
			ksse2_mask(text + index + 32, fold, target, lower_add,
				   upper_low, upper_high),
			ksse2_mask(text + index + 48, fold, target, lower_add,
				   upper_low, upper_high),
		};
		if ((masks[0] | masks[1] | masks[2] | masks[3]) == 0) {
			continue;
		}
		for (size_t block = 0; block < 4; block++) {
			const size_t lane = ksse2_lane(masks[block]);
			if (lane < 16) {
				return index + (block * 16) + lane;
			}
		}
	}
	for (; index + 16 <= length; index += 16) {
		const size_t lane = ksse2_lane(
			ksse2_mask(text + index, fold, target, lower_add,
				   upper_low, upper_high));
		if (lane < 16) {
			return index + lane;
		}
	}
#else
	size_t index = 0;
#endif
	for (; index < length; index++) {
		if (re_fold(text[index], fold) == needle) {
			return index;
		}
	}
	return length;
}

static inline size_t kscan_pair(const uint8_t *text, size_t text_length,
				size_t limit, uint8_t needle0, uint8_t needle1,
				bool fold)
{
	(void)text_length;
#if defined(KERNEL_LITERAL_NEON)
	const uint8x16_t target0 = vdupq_n_u8(needle0);
	const uint8x16_t target1 = vdupq_n_u8(needle1);
	const uint8x16_t lower_add = vdupq_n_u8((uint8_t)('a' - 'A'));
	const uint8x16_t upper_low = vdupq_n_u8((uint8_t)'A');
	const uint8x16_t upper_high = vdupq_n_u8((uint8_t)'Z');
	size_t index = 0;
	for (; index + 65 <= text_length && index < limit; index += 64) {
		const uint8x16_t equal0 = vandq_u8(
			vceqq_u8(kneon_block(text + index, fold, lower_add,
					     upper_low, upper_high),
				 target0),
			vceqq_u8(kneon_block(text + index + 1, fold, lower_add,
					     upper_low, upper_high),
				 target1));
		const uint8x16_t equal1 = vandq_u8(
			vceqq_u8(kneon_block(text + index + 16, fold, lower_add,
					     upper_low, upper_high),
				 target0),
			vceqq_u8(kneon_block(text + index + 17, fold, lower_add,
					     upper_low, upper_high),
				 target1));
		const uint8x16_t equal2 = vandq_u8(
			vceqq_u8(kneon_block(text + index + 32, fold, lower_add,
					     upper_low, upper_high),
				 target0),
			vceqq_u8(kneon_block(text + index + 33, fold, lower_add,
					     upper_low, upper_high),
				 target1));
		const uint8x16_t equal3 = vandq_u8(
			vceqq_u8(kneon_block(text + index + 48, fold, lower_add,
					     upper_low, upper_high),
				 target0),
			vceqq_u8(kneon_block(text + index + 49, fold, lower_add,
					     upper_low, upper_high),
				 target1));
		const uint8x16_t combined = vorrq_u8(vorrq_u8(equal0, equal1),
						     vorrq_u8(equal2, equal3));
		const uint64x2_t bits = vreinterpretq_u64_u8(combined);
		if ((vgetq_lane_u64(bits, 0) | vgetq_lane_u64(bits, 1)) == 0) {
			continue;
		}
		const uint8x16_t equals[4] = { equal0, equal1, equal2, equal3 };
		for (size_t block = 0; block < 4; block++) {
			const size_t lane = kneon_find(equals[block]);
			if (lane < 16) {
				const size_t at = index + (block * 16) + lane;
				return at < limit ? at : limit;
			}
		}
	}
	for (; index + 17 <= text_length && index < limit; index += 16) {
		const uint8x16_t equal = vandq_u8(
			vceqq_u8(kneon_block(text + index, fold, lower_add,
					     upper_low, upper_high),
				 target0),
			vceqq_u8(kneon_block(text + index + 1, fold, lower_add,
					     upper_low, upper_high),
				 target1));
		const size_t lane = kneon_find(equal);
		if (lane < 16) {
			const size_t at = index + lane;
			return at < limit ? at : limit;
		}
	}
#elif defined(KERNEL_LITERAL_SSE2)
	const __m128i target0 = _mm_set1_epi8((char)needle0);
	const __m128i target1 = _mm_set1_epi8((char)needle1);
	const __m128i lower_add = _mm_set1_epi8((char)('a' - 'A'));
	const __m128i upper_low = _mm_set1_epi8((char)('A' - 1));
	const __m128i upper_high = _mm_set1_epi8((char)('Z' + 1));
	size_t index = 0;
	for (; index + 65 <= text_length && index < limit; index += 64) {
		const unsigned int masks[4] = {
			ksse2_mask(text + index, fold, target0, lower_add,
				   upper_low, upper_high) &
				ksse2_mask(text + index + 1, fold, target1,
					   lower_add, upper_low, upper_high),
			ksse2_mask(text + index + 16, fold, target0, lower_add,
				   upper_low, upper_high) &
				ksse2_mask(text + index + 17, fold, target1,
					   lower_add, upper_low, upper_high),
			ksse2_mask(text + index + 32, fold, target0, lower_add,
				   upper_low, upper_high) &
				ksse2_mask(text + index + 33, fold, target1,
					   lower_add, upper_low, upper_high),
			ksse2_mask(text + index + 48, fold, target0, lower_add,
				   upper_low, upper_high) &
				ksse2_mask(text + index + 49, fold, target1,
					   lower_add, upper_low, upper_high),
		};
		if ((masks[0] | masks[1] | masks[2] | masks[3]) == 0) {
			continue;
		}
		for (size_t block = 0; block < 4; block++) {
			const size_t lane = ksse2_lane(masks[block]);
			if (lane < 16) {
				const size_t at = index + (block * 16) + lane;
				return at < limit ? at : limit;
			}
		}
	}
	for (; index + 17 <= text_length && index < limit; index += 16) {
		const unsigned int mask =
			ksse2_mask(text + index, fold, target0, lower_add,
				   upper_low, upper_high) &
			ksse2_mask(text + index + 1, fold, target1, lower_add,
				   upper_low, upper_high);
		const size_t lane = ksse2_lane(mask);
		if (lane < 16) {
			const size_t at = index + lane;
			return at < limit ? at : limit;
		}
	}
#else
	size_t index = 0;
#endif
	for (; index < limit; index++) {
		if (re_fold(text[index], fold) == needle0 &&
		    re_fold(text[index + 1], fold) == needle1) {
			return index;
		}
	}
	return limit;
}
#endif

static inline bool kliteral_matches(const uint8_t *text, const uint8_t *literal,
				    size_t length, bool fold)
{
	if (length > 1 && re_fold(text[1], fold) != literal[1]) {
		return false;
	}
	if (fold) {
		return kliteral_equal(text, literal, length);
	}
	return (bool)(memcmp(text, literal, length) == 0);
}

#if defined(KERNEL_LITERAL_NEON) || defined(KERNEL_LITERAL_SSE2)
static bool kliteral_search_simd(const uint8_t *bytes, size_t text_length,
				 const uint8_t *needle, size_t length,
				 bool fold)
{
	if (length == 0 || text_length < length) {
		return false;
	}
	const size_t limit = text_length - length + 1;
	const uint8_t needle0 = fold ? kascii_lower(needle[0]) : needle[0];
	if (length == 1) {
		return kscan_first(bytes, limit, needle0, fold) < limit;
	}
	const uint8_t needle1 = fold ? kascii_lower(needle[1]) : needle[1];
	size_t cursor = 0;
	size_t candidates = 0;
	while (cursor < limit && candidates < 64) {
		const size_t hit = kscan_first(bytes + cursor, limit - cursor,
					       needle0, fold);
		if (hit == limit - cursor) {
			return false;
		}
		const size_t at = cursor + hit;
		if (kliteral_matches(bytes + at, needle, length, fold)) {
			return true;
		}
		cursor = at + 1;
		candidates++;
	}
	while (cursor < limit) {
		const size_t hit =
			kscan_pair(bytes + cursor, text_length - cursor,
				   limit - cursor, needle0, needle1, fold);
		if (hit == limit - cursor) {
			return false;
		}
		const size_t at = cursor + hit;
		if (kliteral_matches(bytes + at, needle, length, fold)) {
			return true;
		}
		cursor = at + 1;
	}
	return false;
}
#endif

#if !defined(KERNEL_LITERAL_NEON) && !defined(KERNEL_LITERAL_SSE2)
static bool kliteral_search_memchr_at(const uint8_t *bytes,
				      const uint8_t *limit, uint8_t candidate,
				      const uint8_t *needle, size_t length,
				      bool fold)
{
	const uint8_t *cursor = bytes;
	while (cursor < limit) {
		const uint8_t *hit = (const uint8_t *)memchr(
			cursor, candidate, (size_t)(limit - cursor));
		if (hit == nullptr) {
			return false;
		}
		if (kliteral_matches(hit, needle, length, fold)) {
			return true;
		}
		cursor = hit + 1;
	}
	return false;
}

static bool kliteral_search_memchr(const uint8_t *bytes, size_t text_length,
				   const uint8_t *needle, size_t length,
				   bool fold)
{
	if (length == 0 || text_length < length) {
		return false;
	}
	const uint8_t *const limit = bytes + (text_length - length + 1);
	if (!fold) {
		return kliteral_search_memchr_at(bytes, limit, needle[0],
						 needle, length, false);
	}
	const uint8_t first = kascii_lower(needle[0]);
	if (first < 'a' || first > 'z') {
		return kliteral_search_memchr_at(bytes, limit, first, needle,
						 length, true);
	}
	const uint8_t upper = (uint8_t)(first - (uint8_t)('a' - 'A'));
	return (kliteral_search_memchr_at(bytes, limit, first, needle, length,
					  true) ||
		kliteral_search_memchr_at(bytes, limit, upper, needle, length,
					  true)) != 0;
}
#endif

static bool kliteral_search(const uint8_t *bytes, size_t text_length,
			    const uint8_t *needle, size_t length, bool fold)
{
#if defined(KERNEL_LITERAL_NEON) || defined(KERNEL_LITERAL_SSE2)
	return kliteral_search_simd(bytes, text_length, needle, length, fold);
#else
	return kliteral_search_memchr(bytes, text_length, needle, length, fold);
#endif
}

static bool re_literal_scan(const struct kernel_exclusion_program *program,
			    const char *text, size_t text_length)
{
	return kliteral_search((const uint8_t *)(const void *)text, text_length,
			       program->literal_bytes, program->literal_length,
			       program->case_insensitive);
}

kernel_status
kernel_exclusion_matches(const struct kernel_exclusion_program *program,
			 kernel_slice text, bool *out_matches)
{
	const char *bytes = (const char *)(const void *)text.ptr;
	const size_t text_length = text.len;
	if (program == nullptr || (bytes == nullptr && text_length > 0) ||
	    out_matches == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (program->literal) {
		*out_matches = re_literal_scan(program, bytes, text_length);
		return KERNEL_STATUS_OK;
	}
	if (program->required_length != 0 &&
	    program->required_length <= KERNEL_EXCLUSION_MAX_PATTERN &&
	    !kliteral_search((const uint8_t *)(const void *)bytes, text_length,
			     program->required_bytes, program->required_length,
			     program->case_insensitive)) {
		*out_matches = false;
		return KERNEL_STATUS_OK;
	}

	uint32_t stamps[KERNEL_EXCLUSION_MAX_NODES];
	memset(stamps, 0, program->count * sizeof(stamps[0]));
	uint32_t stamp = 0;
	uint16_t current[KERNEL_EXCLUSION_MAX_NODES];
	size_t current_count = 0;
	kbits start_bytes = { 0 };
	bool start_any = false;
	bool start_matches_empty = false;
	{
		uint16_t seed[KERNEL_EXCLUSION_MAX_NODES];
		size_t seed_count = 0;
		re_add_state(program, seed, &seed_count, program->start, 0,
			     true, stamps, ++stamp);
		for (size_t index = 0; index < seed_count; index++) {
			const struct kernel_exclusion_node *node =
				&program->nodes[seed[index]];
			switch (node->op) {
			case KN_CHAR:
				kbits_add(start_bytes, node->ch);
				break;
			case KN_CLASS:
				kbits_or(start_bytes, node->class_bitmap);
				break;
			case KN_ANY:
				start_any = true;
				break;
			case KN_MATCH:
				start_matches_empty = true;
				break;
			default:
				break;
			}
		}
	}
	re_add_state(program, current, &current_count, program->start, 0,
		     text_length == 0, stamps, ++stamp);
	uint16_t start_states[KERNEL_EXCLUSION_MAX_NODES];
	size_t start_count = 0;
	re_add_state(program, start_states, &start_count, program->start, 1,
		     false, stamps, ++stamp);
	const bool fold = program->case_insensitive;
	for (size_t position = 0; position < text_length; position++) {
		const uint8_t ch = re_fold((uint8_t)bytes[position], fold);
		const bool last = position + 1 == text_length;
		const uint32_t position_stamp = ++stamp;
		uint16_t next[KERNEL_EXCLUSION_MAX_NODES];
		size_t next_count = 0;
		bool matched = false;
		for (size_t scan = 0; scan < current_count; scan++) {
			const uint16_t state = current[scan];
			const struct kernel_exclusion_node *node =
				&program->nodes[state];
			bool satisfied = false;
			switch (node->op) {
			case KN_CHAR:
				satisfied = ch == node->ch;
				break;
			case KN_ANY:
				satisfied = ch != '\0';
				break;
			case KN_CLASS:
				satisfied = kbits_has(node->class_bitmap, ch);
				break;
			case KN_MATCH:
				matched = true;
				break;
			default:
				break;
			}
			if (satisfied) {
				re_add_state(program, next, &next_count,
					     node->out, position + 1, last,
					     stamps, position_stamp);
			}
		}
		if (matched) {
			*out_matches = true;
			return KERNEL_STATUS_OK;
		}

		const uint8_t upcoming =
			position + 1 < text_length ?
				re_fold((uint8_t)bytes[position + 1], fold) :
				0;
		if (start_matches_empty || start_any ||
		    (position + 1 < text_length &&
		     kbits_has(start_bytes, upcoming))) {
			if (last) {
				re_add_state(program, next, &next_count,
					     program->start, position + 1, true,
					     stamps, position_stamp);
			} else {
				re_merge_states(next, &next_count, start_states,
						start_count, stamps,
						position_stamp);
			}
		}
		memcpy(current, next, next_count * sizeof(uint16_t));
		current_count = next_count;
		if (current_count == 0) {
			const char *hit = re_next_start(bytes, position + 1,
							text_length, fold,
							start_bytes, start_any);
			if (hit == nullptr) {
				break;
			}
			position = (size_t)(hit - bytes) - 1;
			if (position + 1 == text_length) {
				re_add_state(program, current, &current_count,
					     program->start, position + 1, true,
					     stamps, ++stamp);
			} else {
				++stamp;
				re_merge_states(current, &current_count,
						start_states, start_count,
						stamps, stamp);
			}
			continue;
		}
	}
	for (size_t scan = 0; scan < current_count; scan++) {
		if (program->nodes[current[scan]].op == KN_MATCH) {
			*out_matches = true;
			return KERNEL_STATUS_OK;
		}
	}
	*out_matches = false;
	return KERNEL_STATUS_OK;
}

#define SET_EDGE_NONE UINT16_MAX

static uint16_t set_edge_find(const struct kernel_exclusion_set *set,
			      uint16_t node, uint8_t byte)
{
	if (set->built) {
		uint16_t low = set->nodes[node].edge_head;
		uint16_t high = (uint16_t)(low + set->nodes[node].edge_count);
		while (low < high) {
			const uint16_t mid =
				(uint16_t)(low + ((high - low) / 2));
			if (set->edges[mid].byte < byte) {
				low = (uint16_t)(mid + 1);
			} else {
				high = mid;
			}
		}
		return low < (uint16_t)(set->nodes[node].edge_head +
					set->nodes[node].edge_count) &&
				       set->edges[low].byte == byte ?
			       set->edges[low].node :
			       SET_EDGE_NONE;
	}
	for (uint16_t index = set->nodes[node].edge_head;
	     index != SET_EDGE_NONE; index = set->edges[index].next) {
		if (set->edges[index].byte == byte) {
			return set->edges[index].node;
		}
	}
	return SET_EDGE_NONE;
}

static uint16_t set_goto_create(struct kernel_exclusion_set *set, uint16_t node,
				uint8_t byte)
{
	uint16_t hit = set_edge_find(set, node, byte);
	if (hit != SET_EDGE_NONE) {
		return hit;
	}
	if (set->node_count >= KERNEL_EXCLUSION_SET_MAX_NODES ||
	    set->edge_count >= KERNEL_EXCLUSION_SET_MAX_EDGES) {
		return SET_EDGE_NONE;
	}
	struct kernel_exclusion_set_edge *edge = &set->edges[set->edge_count];
	edge->byte = byte;
	edge->node = set->node_count;
	edge->next = set->nodes[node].edge_head;
	set->nodes[node].edge_head = set->edge_count;
	struct kernel_exclusion_set_node *child = &set->nodes[set->node_count];
	child->edge_head = SET_EDGE_NONE;
	child->edge_count = 0;
	child->failure = 0;
	child->output = 0;
	set->node_count++;
	set->edge_count++;
	return (uint16_t)(set->node_count - 1);
}

kernel_status kernel_exclusion_set_reset(struct kernel_exclusion_set *set)
{
	if (set == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	memset(set, 0, sizeof(*set));
	set->nodes[0].edge_head = SET_EDGE_NONE;
	set->node_count = 1;
	return KERNEL_STATUS_OK;
}

kernel_status
kernel_exclusion_set_add(struct kernel_exclusion_set *set,
			 const struct kernel_exclusion_program *program)
{
	if (set == nullptr || program == nullptr || set->built) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (set->rule_count >= KERNEL_EXCLUSION_SET_MAX_RULES) {
		return KERNEL_STATUS_RESOURCE_LIMIT;
	}

	if (set->rule_count > 0 &&
	    set->case_insensitive != program->case_insensitive) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	set->case_insensitive = program->case_insensitive;
	const uint64_t rule_bit = UINT64_C(1) << set->rule_count;
	const size_t length = program->required_length;
	if (length == 0) {
		set->always |= rule_bit;
		set->rule_count++;
		return KERNEL_STATUS_OK;
	}
	uint16_t current = 0;
	for (size_t index = 0; index < length; index++) {
		current = set_goto_create(set, current,
					  program->required_bytes[index]);
		if (current == SET_EDGE_NONE) {
			return KERNEL_STATUS_RESOURCE_LIMIT;
		}
	}
	set->nodes[current].output |= rule_bit;
	set->rule_count++;
	return KERNEL_STATUS_OK;
}

kernel_status kernel_exclusion_set_build(struct kernel_exclusion_set *set)
{
	if (set == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (set->built) {
		return KERNEL_STATUS_OK;
	}
	uint16_t queue[KERNEL_EXCLUSION_SET_MAX_NODES];
	size_t head = 0;
	size_t tail = 0;
	for (uint16_t index = set->nodes[0].edge_head; index != SET_EDGE_NONE;
	     index = set->edges[index].next) {
		const uint16_t child = set->edges[index].node;
		set->nodes[child].failure = 0;
		queue[tail++] = child;
	}
	while (head < tail) {
		const uint16_t state = queue[head++];
		const struct kernel_exclusion_set_node *node =
			&set->nodes[state];
		set->nodes[state].output |= set->nodes[node->failure].output;
		for (uint16_t index = node->edge_head; index != SET_EDGE_NONE;
		     index = set->edges[index].next) {
			const uint16_t child = set->edges[index].node;
			uint16_t candidate = node->failure;
			uint16_t target = SET_EDGE_NONE;
			for (;;) {
				target = set_edge_find(set, candidate,
						       set->edges[index].byte);
				if (target != SET_EDGE_NONE || candidate == 0) {
					break;
				}
				candidate = set->nodes[candidate].failure;
			}
			set->nodes[child].failure =
				(uint16_t)(target != SET_EDGE_NONE &&
							   target != child ?
						   target :
						   0);
			queue[tail++] = child;
		}
	}
	{
		uint16_t offsets[KERNEL_EXCLUSION_SET_MAX_NODES] = { 0 };
		uint16_t total = 0;
		for (uint16_t node = 0; node < set->node_count; node++) {
			offsets[node] = total;
			for (uint16_t index = set->nodes[node].edge_head;
			     index != SET_EDGE_NONE;
			     index = set->edges[index].next) {
				total++;
			}
		}
		struct kernel_exclusion_set_edge
			sorted[KERNEL_EXCLUSION_SET_MAX_EDGES];
		for (uint16_t node = 0; node < set->node_count; node++) {
			struct kernel_exclusion_set_edge run[256];
			uint16_t count = 0;
			for (uint16_t index = set->nodes[node].edge_head;
			     index != SET_EDGE_NONE;
			     index = set->edges[index].next) {
				run[count++] = set->edges[index];
			}
			for (uint16_t i = 1; i < count; i++) {
				const struct kernel_exclusion_set_edge key =
					run[i];
				uint16_t j = i;
				while (j > 0 && run[j - 1].byte > key.byte) {
					run[j] = run[j - 1];
					j--;
				}
				run[j] = key;
			}
			memcpy(&sorted[offsets[node]], run,
			       count * sizeof(*run));
			set->nodes[node].edge_head = offsets[node];
			set->nodes[node].edge_count = count;
		}
		memcpy(set->edges, sorted,
		       set->edge_count * sizeof(*set->edges));
	}
	memset(set->root_goto, SET_EDGE_NONE, sizeof(set->root_goto));
	const uint16_t first = set->nodes[0].edge_head;
	for (uint16_t index = 0; index < set->nodes[0].edge_count &&
				 first + index < KERNEL_EXCLUSION_SET_MAX_EDGES;
	     index++) {
		const uint16_t edge = (uint16_t)(first + index);
		set->root_goto[set->edges[edge].byte] = set->edges[edge].node;
	}
	set->built = true;
	return KERNEL_STATUS_OK;
}

kernel_status
kernel_exclusion_set_candidates(const struct kernel_exclusion_set *set,
				kernel_slice text, uint64_t *out_mask)
{
	const char *bytes = (const char *)(const void *)text.ptr;
	const size_t text_length = text.len;
	if (set == nullptr || (bytes == nullptr && text_length > 0) ||
	    out_mask == nullptr) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	if (!set->built) {
		return KERNEL_STATUS_INVALID_CALL;
	}
	uint64_t mask = set->always;
	uint16_t current = 0;
	const bool fold = set->case_insensitive;
	for (size_t index = 0; index < text_length; index++) {
		const uint8_t byte = re_fold((uint8_t)bytes[index], fold);
		for (;;) {
			const uint16_t hit =
				current == 0 ?
					set->root_goto[byte] :
					set_edge_find(set, current, byte);
			if (hit != SET_EDGE_NONE) {
				current = hit;
				break;
			}
			if (current == 0) {
				break;
			}
			current = set->nodes[current].failure;
		}
		mask |= set->nodes[current].output;
	}
	*out_mask = mask;
	return KERNEL_STATUS_OK;
}
