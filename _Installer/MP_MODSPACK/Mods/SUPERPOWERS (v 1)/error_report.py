#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
civ5_mod_lint.py - static checker for Civilization V mods (Lua 5.1, XML, SQL, .modinfo)

Pure standard library (Python 3.7+). Optional: 'pip install lupa' to also compile every file with real Lua 5.1.

USAGE
    python civ5_mod_lint.py path/to/your/mod
    python civ5_mod_lint.py . --min-severity info          # show everything, incl. noisy hints
    python civ5_mod_lint.py . --errors-only                # report only errors, no warnings/info
    python civ5_mod_lint.py . -o my_report.txt             # write the text report to a chosen file
    (a text report, most important errors first, is always written to civ5_error_report.txt;
     use --console to also print the full list, --no-report to skip the file)
    python civ5_mod_lint.py . --schema CivilizationV.db    # validate tables/columns/types against the real DB
    python civ5_mod_lint.py . --schema Civ5DebugDatabase.db --simulate   # actually apply your SQL/XML to a copy

WHAT IT CHECKS
  Lua (Lua 5.1 rules, own lexer + parser, so it works without luac)
    * syntax errors with line numbers; Lua 5.1 specific rules:
        - no goto / labels / continue / empty ';' statements / bitwise ops / '//' / '+=' / integer suffixes
        - 'return' and 'break' must be the LAST statement of a block
        - "ambiguous syntax (function call x new statement)" for a '(' starting a new line
        - nested [[ ]] long strings, malformed numbers like 1..2, bad escapes (\\x, \\z, \\u)
        - 200 locals / 60 upvalues per function limits
    * Lua 5.2+/5.3+ APIs that don't exist in 5.1 (table.unpack, utf8, bit32, math.type, load(string) ...)
    * APIs that Civ 5 sandboxes away (io, require, dofile, package, os.execute ...)
    * common bugs: global leaks, handler registered before it is defined, Add(Handler()) instead of Add(Handler),
      duplicate table keys, modifying a table while iterating it, 'while true' without exit,
      string.format arg count/spec errors, Game.Rand without description, ':' vs '.' mistakes,
      chained calls on functions that can return nil (GetCapitalCity():..., GetPlotCity():...),
      Controls.X used in Lua but missing in the paired UI .xml, possibly-undefined globals
    * MULTIPLAYER / DETERMINISM / OOS risks:
        - math.random / os.time / os.clock / os.date in gameplay code (use Game.Rand)
        - Game.GetActivePlayer()/GetActiveTeam()/UI.* inside gameplay (GameEvents) code
        - UI-side scripts that change game state directly (desync)
        - pairs() iteration order feeding game state, floating point math, Locale text in logic
        - mixing GameEvents + UI objects in one file
  XML  : well-formedness (with helpful hints), GameData structure (Row/Update/Where/Set/Delete),
         duplicate Types/Tags, empty/duplicate columns, [COLOR]/[ENDCOLOR] markup balance,
         UI Context XML duplicate IDs, optional column/table validation against a schema
  SQL  : real SQLite syntax check, unterminated strings (unescaped apostrophes), INSERT column/value count
         mismatches, UPDATE/DELETE without WHERE, double-quoted strings, features too new for Civ 5's old
         SQLite, duplicate Types/Tags, optional schema validation and full simulation
  .modinfo: GUID/version, missing/unlisted files, ImportIntoVFS for Lua, actions pointing to missing files,
         AffectsSavedGames vs. gameplay changes (multiplayer), etc.

Silence a line with a comment containing  lint:ignore   (e.g.  -- lint:ignore  or  <!-- lint:ignore -->).
Exit status: 1 if any ERROR (or WARNING with --fail-on warning), else 0.
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import xml.parsers.expat as expat
from collections import defaultdict, namedtuple

sys.setrecursionlimit(20000)

ERROR, WARNING, INFO = 3, 2, 1
SEV_NAME = {3: "ERROR", 2: "WARNING", 1: "INFO"}
SEV_BY_NAME = {"error": 3, "warning": 2, "info": 1}

Issue = namedtuple("Issue", "path line sev code msg")


# ----------------------------------------------------------------------------
# reporting / file helpers
# ----------------------------------------------------------------------------
class Report:
    def __init__(self, ignore):
        self.items = []
        self.seen = set()
        self.ignore = set(ignore or [])
        self.suppress = {}

    def add(self, path, line, sev, code, msg):
        if code in self.ignore:
            return
        if line in self.suppress.get(path, ()):
            return
        key = (path, line, code, msg)
        if key in self.seen:
            return
        self.seen.add(key)
        self.items.append(Issue(path, line, sev, code, msg))

    def has(self, path, code):
        return any(i.path == path and i.code == code for i in self.items)


def read_bytes(path):
    with open(path, "rb") as f:
        return f.read()


def decode_file(path, rep, kind):
    data = read_bytes(path)
    bom = data.startswith(b"\xef\xbb\xbf")
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError as e:
        line = data[: e.start].count(b"\n") + 1
        rep.add(path, line, ERROR, kind + "-encoding",
                "file is not valid UTF-8 (byte 0x%02x at offset %d). Save it as UTF-8." % (data[e.start], e.start))
        text = data.decode("utf-8", "replace")
    sup = set()
    for n, l in enumerate(text.split("\n"), 1):
        if "lint:ignore" in l:
            sup.add(n)
            if l.strip().startswith(("--", "<!--")):
                sup.add(n + 1)
    rep.suppress[path] = sup
    return text, bom


# ----------------------------------------------------------------------------
# Lua 5.1 lexer
# ----------------------------------------------------------------------------
T = namedtuple("T", "type val line")  # type: name kw num str op eof

KEYWORDS = {"and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in", "local",
            "nil", "not", "or", "repeat", "return", "then", "true", "until", "while"}
NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
LONG_OPEN = re.compile(r"\[(=*)\[")
DEC_NUM = re.compile(r"([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$")
HEX_NUM = re.compile(r"0[xX][0-9a-fA-F]+$")
DIGITS = "0123456789"
ALNUM_ = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

BAD2 = {
    "!=": "'!=' is not Lua; use '~='",
    "+=": "Lua has no compound assignment; write x = x + ...",
    "-=": "Lua has no compound assignment; write x = x - ...",
    "*=": "Lua has no compound assignment; write x = x * ...",
    "/=": "Lua has no compound assignment; write x = x / ...",
    "%=": "Lua has no compound assignment; write x = x % ...",
    "^=": "Lua has no compound assignment; write x = x ^ ...",
    "//": "'//' (integer division) does not exist in Lua 5.1; use math.floor(a / b)",
    "&&": "use 'and' instead of '&&'",
    "||": "use 'or' instead of '||'",
    "<<": "bit shifts do not exist in Lua 5.1; multiply/divide by 2^n instead",
    ">>": "bit shifts do not exist in Lua 5.1; multiply/divide by 2^n instead",
    "::": "labels / goto are Lua 5.2+ and do not exist in Lua 5.1",
    "++": "Lua has no '++'; write x = x + 1",
    "**": "use '^' for exponentiation",
    "<>": "use '~=' for not-equal",
}
BAD1 = {
    "!": "'!' is not Lua; use 'not' (or '~=' for not-equal)",
    "&": "bitwise operators do not exist in Lua 5.1 (use 'and' for logic, or emulate with arithmetic)",
    "|": "bitwise operators do not exist in Lua 5.1 (use 'or' for logic, or emulate with arithmetic)",
    "~": "'~' (bitwise not/xor) does not exist in Lua 5.1 (did you mean '~=' ?)",
}


def lex_lua(src, emit):
    """Returns (tokens, ok). Errors are emitted through emit(line, sev, code, msg)."""
    toks = []
    i, n, line = 0, len(src), 1
    ok = True

    def err(msg, code="lua-syntax", ln=None):
        nonlocal ok
        ok = False
        emit(ln or line, ERROR, code, msg)

    while i < n:
        c = src[i]
        if c == "\n":
            line += 1
            i += 1
            continue
        if c in " \t\r\f\v":
            i += 1
            continue
        if c == "-" and src.startswith("--", i):
            i += 2
            m = LONG_OPEN.match(src, i)
            if m:
                close = "]" + "=" * len(m.group(1)) + "]"
                end = src.find(close, m.end())
                if end < 0:
                    err("unfinished long comment", ln=line)
                    return toks, False
                line += src.count("\n", i, end + len(close))
                i = end + len(close)
            else:
                j = src.find("\n", i)
                i = n if j < 0 else j
            continue
        if c == "[":
            m = LONG_OPEN.match(src, i)
            if m:
                level = len(m.group(1))
                close = "]" + "=" * level + "]"
                end = src.find(close, m.end())
                if end < 0:
                    err("unfinished long string", ln=line)
                    return toks, False
                content = src[m.end():end]
                if level == 0 and "[[" in content:
                    k = content.index("[[")
                    err("nesting of [[...]] is not allowed in Lua 5.1 (use [=[ ... ]=] for the outer string)",
                        ln=line + content.count("\n", 0, k))
                toks.append(T("str", content, line))
                line += src.count("\n", i, end + len(close))
                i = end + len(close)
                continue
            if src.startswith("[=", i):
                err("invalid long string delimiter")
                i += 1
                continue
        if c in "'\"":
            j = i + 1
            start_line = line
            while True:
                if j >= n:
                    err("unfinished string (reached end of file)", ln=start_line)
                    return toks, False
                ch = src[j]
                if ch == c:
                    break
                if ch == "\n":
                    err("unfinished string (missing closing quote on this line; apostrophes/quotes inside need "
                        "escaping with \\)", ln=line)
                    return toks, False
                if ch == "\\":
                    nx = src[j + 1:j + 2]
                    if nx in ("x", "z", "u"):
                        emit(line, WARNING, "lua-not-5.1",
                             "escape '\\%s' does not exist in Lua 5.1 (it silently becomes the letter '%s')" % (nx, nx))
                    elif nx and nx in DIGITS:
                        k = j + 1
                        while k < n and k < j + 4 and src[k] in DIGITS:
                            k += 1
                        if int(src[j + 1:k]) > 255:
                            err("escape sequence too large (decimal escapes must be <= 255)")
                        j = k
                        continue
                    elif nx == "\n":
                        line += 1
                    elif nx == "\r" and src[j + 2:j + 3] == "\n":
                        line += 1
                        j += 1
                    j += 2
                    continue
                j += 1
            toks.append(T("str", src[i + 1:j], start_line))
            i = j + 1
            continue
        if c in DIGITS or (c == "." and src[i + 1:i + 2] in tuple(DIGITS) and src[i + 1:i + 2] != ""):
            j = i + 1
            while j < n and (src[j] in DIGITS or src[j] == "."):
                j += 1
            if j < n and src[j] in "eE":
                j += 1
                if j < n and src[j] in "+-":
                    j += 1
            while j < n and src[j] in ALNUM_:
                j += 1
            text = src[i:j]
            if not (HEX_NUM.match(text) or DEC_NUM.match(text)):
                hint = ""
                if ".." in text:
                    hint = " (write '1 .. x' with spaces: '1..x' is lexed as a malformed number in Lua 5.1)"
                err("malformed number near '%s'%s" % (text, hint))
            toks.append(T("num", text, line))
            i = j
            continue
        m = NAME_RE.match(src, i)
        if m:
            w = m.group(0)
            toks.append(T("kw" if w in KEYWORDS else "name", w, line))
            i = m.end()
            continue
        three, two = src[i:i + 3], src[i:i + 2]
        if three == "...":
            toks.append(T("op", "...", line))
            i += 3
            continue
        if two in BAD2:
            err("unexpected symbol '%s': %s" % (two, BAD2[two]), "lua-not-5.1")
            i += 2
            continue
        if two in ("==", "~=", "<=", ">=", ".."):
            toks.append(T("op", two, line))
            i += 2
            continue
        if c in "+-*/%^#<>=(){}[];:,.":
            toks.append(T("op", c, line))
            i += 1
            continue
        if c in BAD1:
            err("unexpected symbol '%s': %s" % (c, BAD1[c]), "lua-not-5.1")
        elif ord(c) > 127:
            err("unexpected symbol near '<\\%d>' (non-ASCII character outside a string/comment)" % ord(c))
        else:
            err("unexpected symbol near '%s'" % c)
        i += 1
    return toks, ok


# ----------------------------------------------------------------------------
# Lua 5.1 parser (validating + light scope analysis)
# ----------------------------------------------------------------------------
class ParseError(Exception):
    def __init__(self, line, msg):
        Exception.__init__(self, msg)
        self.line = line
        self.msg = msg


class Expr:
    __slots__ = ("kind", "name", "val", "var", "line", "ridx", "chain", "args")

    def __init__(self, kind, line, name=None, val=None):
        self.kind, self.line, self.name, self.val = kind, line, name, val
        self.var = None
        self.ridx = None
        self.chain = []
        self.args = None


class LVar:
    __slots__ = ("name", "line", "used", "param")

    def __init__(self, name, line, param):
        self.name, self.line, self.used, self.param = name, line, False, param


class FuncState:
    def __init__(self, parent, vararg):
        self.parent, self.vararg = parent, vararg
        self.blocks = []
        self.active = 0
        self.upvals = set()
        self.line = 1
        self.limit_reported = False


class LuaParser:
    def __init__(self, toks, report):
        last = toks[-1].line if toks else 1
        self.t = list(toks) + [T("eof", "<eof>", last)]
        self.i = 0
        self.report = report
        self.fs = None
        self.global_reads = []
        self.global_defs = {}
        self.global_writes = []
        self.local_defs = {}
        self.pending_regs = []
        self.unresolved_regs = []
        self.calls = []
        self.loops = []
        self.includes = []

    # -- token helpers
    @property
    def tok(self):
        return self.t[self.i]

    def peek(self, k=1):
        return self.t[min(self.i + k, len(self.t) - 1)]

    def next(self):
        t = self.t[self.i]
        if t.type != "eof":
            self.i += 1
        return t

    def is_op(self, v):
        t = self.tok
        return t.type in ("op", "kw") and t.val == v

    def accept(self, v):
        if self.is_op(v):
            self.next()
            return True
        return False

    @staticmethod
    def near(t):
        return t.val

    def error(self, msg, line=None):
        raise ParseError(line or self.tok.line, msg)

    def expect(self, v):
        if self.accept(v):
            return
        t = self.tok
        hint = ""
        if v == "then" and t.type == "op" and t.val == "=":
            hint = " (did you mean '==' in the condition?)"
        elif v == "do" and t.type == "kw" and t.val == "then":
            hint = " ('while'/'for' use 'do', not 'then')"
        elif v == "then" and t.type == "kw" and t.val == "do":
            hint = " ('if' uses 'then', not 'do')"
        self.error("'%s' expected near '%s'%s" % (v, self.near(t), hint))

    def expect_match(self, what, who, line):
        if self.accept(what):
            return
        t = self.tok
        if line == t.line:
            self.error("'%s' expected near '%s'" % (what, self.near(t)))
        self.error("'%s' expected (to close '%s' at line %d) near '%s'" % (what, who, line, self.near(t)))

    def expect_name(self):
        t = self.tok
        if t.type != "name":
            hint = ""
            if t.type == "kw":
                hint = " ('%s' is a reserved word in Lua)" % t.val
            self.error("<name> expected near '%s'%s" % (self.near(t), hint))
        self.next()
        return t.val

    # -- scopes
    def open_block(self):
        self.fs.blocks.append([])

    def close_block(self):
        blk = self.fs.blocks.pop()
        self.fs.active -= len(blk)
        for v in blk:
            if not v.used and not v.param and not v.name.startswith("_") and v.name != "self":
                self.report(v.line, INFO, "lua-unused-local", "local '%s' is assigned but never used" % v.name)

    def declare(self, name, line, param=False):
        v = LVar(name, line, param)
        self.fs.blocks[-1].append(v)
        self.fs.active += 1
        if self.fs.active > 200 and not self.fs.limit_reported:
            self.fs.limit_reported = True
            self.report(line, ERROR, "lua-limit",
                        "too many local variables (Lua 5.1 limit is 200 per function; function starts at line %d)"
                        % self.fs.line)
        if not param:
            self.local_defs.setdefault(name, []).append(line)
        return v

    def resolve(self, name):
        fs = self.fs
        crossed = []
        while fs is not None:
            for blk in reversed(fs.blocks):
                for v in reversed(blk):
                    if v.name == name:
                        v.used = True
                        for f in crossed:
                            f.upvals.add(id(v))
                        return v
            crossed.append(fs)
            fs = fs.parent
        return None

    # -- grammar
    def parse_chunk(self):
        self.fs = FuncState(None, True)
        self.open_block()
        self.stat_list()
        if self.tok.type != "eof":
            t = self.tok
            hint = ""
            if t.type == "kw" and t.val in ("end", "else", "elseif", "until"):
                hint = " (stray '%s': an earlier block was already closed, or an 'end' is duplicated)" % t.val
            self.error("'<eof>' expected near '%s'%s" % (self.near(t), hint))
        self.close_block()
        self.finish()

    def finish(self):
        for line, name in self.pending_regs:
            if name in self.global_defs:
                self.report(line, ERROR, "civ-handler-order",
                            "handler '%s' is passed to Add() here but is only defined later (line %d) - at this point "
                            "it is nil. Move the Add() call below the function definition."
                            % (name, self.global_defs[name]))
            elif any(l > line for l in self.local_defs.get(name, [])):
                self.report(line, ERROR, "civ-handler-order",
                            "handler '%s' is a local function defined AFTER this Add() call; here the name resolves to "
                            "an undefined global (nil)." % name)
            else:
                self.unresolved_regs.append((line, name))

    def block_follow(self):
        t = self.tok
        return t.type == "eof" or (t.type == "kw" and t.val in ("else", "elseif", "end", "until"))

    def block(self):
        self.open_block()
        self.stat_list()
        self.close_block()

    def stat_list(self):
        while not self.block_follow():
            last = self.statement()
            self.accept(";")
            if last:
                if not self.block_follow():
                    self.error("'%s' must be the last statement of a block in Lua 5.1 (found '%s' after it; wrap "
                               "it in 'do %s end' if intended)" % (last, self.near(self.tok), last))
                break

    def statement(self):
        t = self.tok
        line = t.line
        if t.type == "kw":
            v = t.val
            if v == "if":
                return self.if_stat(line)
            if v == "while":
                self.next()
                cond = self.expr()
                self.expect("do")
                bs = self.i
                self.block()
                self.loops.append(("while", line, cond, bs, self.i))
                self.expect_match("end", "while", line)
                return None
            if v == "do":
                self.next()
                self.block()
                self.expect_match("end", "do", line)
                return None
            if v == "for":
                return self.for_stat(line)
            if v == "repeat":
                self.next()
                self.open_block()
                bs = self.i
                self.stat_list()
                be = self.i
                self.expect_match("until", "repeat", line)
                cond = self.expr()
                self.close_block()
                self.loops.append(("repeat", line, cond, bs, be))
                return None
            if v == "function":
                return self.function_stat(line)
            if v == "local":
                return self.local_stat(line)
            if v == "return":
                self.next()
                if not self.block_follow() and not self.is_op(";"):
                    self.explist()
                return "return"
            if v == "break":
                self.next()
                return "break"
        if t.type == "op" and t.val == ";":
            self.error("unexpected symbol near ';' (empty statements are not allowed in Lua 5.1 - remove the "
                       "extra ';')")
        return self.expr_stat()

    def if_stat(self, line):
        self.next()
        self.expr()
        self.expect("then")
        self.block()
        while self.tok.type == "kw" and self.tok.val == "elseif":
            self.next()
            self.expr()
            self.expect("then")
            self.block()
        if self.accept("else"):
            self.block()
        self.expect_match("end", "if", line)
        return None

    def for_stat(self, line):
        self.next()
        n1 = self.expect_name()
        if self.is_op("="):
            self.next()
            self.expr()
            self.expect(",")
            self.expr()
            if self.accept(","):
                self.expr()
            self.expect("do")
            self.open_block()
            self.declare(n1, line, True)
            bs = self.i
            self.block()
            self.loops.append(("fornum", line, None, bs, self.i))
            self.close_block()
        else:
            names = [n1]
            while self.accept(","):
                names.append(self.expect_name())
            self.expect("in")
            es = self.i
            self.explist()
            ee = self.i
            self.expect("do")
            self.open_block()
            for nm in names:
                self.declare(nm, line, True)
            bs = self.i
            self.block()
            self.loops.append(("forin", line, (es, ee), bs, self.i))
            self.close_block()
        self.expect_match("end", "for", line)
        return None

    def function_stat(self, line):
        self.next()
        first = self.expect_name()
        var = self.resolve(first)
        chain = [first]
        method = False
        while True:
            if self.accept("."):
                chain.append(self.expect_name())
            elif self.accept(":"):
                chain.append(self.expect_name())
                method = True
                break
            else:
                break
        if len(chain) == 1 and var is None:
            self.global_writes.append((first, line, self.fs.parent is not None))
            self.global_defs.setdefault(first, line)
        elif var is None:
            self.global_reads.append([first, line])
        self.funcbody(line, method)
        return None

    def local_stat(self, line):
        self.next()
        if self.accept("function"):
            name = self.expect_name()
            self.declare(name, line)
            self.funcbody(line, False)
            return None
        names = [self.expect_name()]
        while self.accept(","):
            names.append(self.expect_name())
        t = self.tok
        if t.type == "op" and t.val == "<" and self.peek().type == "name" and self.peek(2).val == ">":
            self.error("attributes like 'local x <%s>' are Lua 5.4 syntax and do not exist in Lua 5.1"
                       % self.peek().val)
        if self.accept("="):
            self.explist()
        for nm in names:
            self.declare(nm, line)
        return None

    def expr_stat(self):
        line = self.tok.line
        e = self.suffixed()
        t = self.tok
        if t.type == "op" and t.val in ("=", ","):
            targets = [e]
            while self.accept(","):
                targets.append(self.suffixed())
            self.expect("=")
            self.explist()
            for tg in targets:
                if tg.kind not in ("name", "index"):
                    self.error("syntax error near '=' (cannot assign to this expression)", line)
                if tg.kind == "name" and tg.var is None:
                    if tg.ridx is not None:
                        self.global_reads[tg.ridx] = None
                    self.global_writes.append((tg.name, tg.line, self.fs.parent is not None))
                    self.global_defs.setdefault(tg.name, tg.line)
            return None
        if e.kind != "call":
            hint = ""
            if e.kind == "name" and e.name == "continue":
                hint = " ('continue' does not exist in Lua; wrap the rest of the loop body in an 'if', or use " \
                       "'repeat ... until true' with 'break')"
            elif e.kind == "name" and e.name == "goto":
                hint = " ('goto' does not exist in Lua 5.1)"
            elif t.type == "op" and t.val == "==":
                hint = " ('==' is comparison; did you mean assignment '='?)"
            elif e.kind == "name" and t.type == "name":
                hint = " (missing operator, ',' or '=' between '%s' and '%s'?)" % (e.name, t.val)
            self.error("syntax error near '%s'%s" % (self.near(t), hint))
        return None

    def explist(self):
        out = [self.expr()]
        while self.accept(","):
            out.append(self.expr())
        return out

    def is_unary(self):
        t = self.tok
        return (t.type == "kw" and t.val == "not") or (t.type == "op" and t.val in ("-", "#"))

    def is_binop(self):
        t = self.tok
        if t.type == "op":
            return t.val in ("+", "-", "*", "/", "%", "^", "..", "==", "~=", "<", "<=", ">", ">=")
        return t.type == "kw" and t.val in ("and", "or")

    def expr(self):
        unary = False
        while self.is_unary():
            self.next()
            unary = True
        e = self.simple_expr()
        binop = False
        while self.is_binop():
            self.next()
            binop = True
            while self.is_unary():
                self.next()
            self.simple_expr()
        if unary or binop:
            e = Expr("expr", e.line)
        return e

    def simple_expr(self):
        t = self.tok
        if t.type == "num":
            self.next()
            return Expr("num", t.line, val=t.val)
        if t.type == "str":
            self.next()
            return Expr("str", t.line, val=t.val)
        if t.type == "kw" and t.val in ("nil", "true", "false"):
            self.next()
            return Expr("const", t.line, val=t.val)
        if t.type == "op" and t.val == "...":
            if not self.fs.vararg:
                self.error("cannot use '...' outside a vararg function")
            self.next()
            return Expr("vararg", t.line)
        if t.type == "op" and t.val == "{":
            self.table()
            return Expr("table", t.line)
        if t.type == "kw" and t.val == "function":
            self.next()
            self.funcbody(t.line, False)
            return Expr("function", t.line)
        return self.suffixed()

    def table(self):
        line = self.tok.line
        self.expect("{")
        keys = {}
        while not self.is_op("}"):
            t = self.tok
            if t.type == "name" and self.peek().type == "op" and self.peek().val == "=":
                self.next()
                self.next()
                self.note_key(keys, t.val, t.line)
                self.expr()
            elif t.type == "op" and t.val == "[":
                self.next()
                k = self.expr()
                self.expect("]")
                self.expect("=")
                if k.kind in ("str", "num"):
                    self.note_key(keys, k.val, k.line)
                self.expr()
            else:
                self.expr()
            if not (self.accept(",") or self.accept(";")):
                break
        self.expect_match("}", "{", line)

    def note_key(self, keys, key, line):
        if key in keys:
            self.report(line, WARNING, "lua-dup-key",
                        "duplicate key '%s' in table constructor (first used on line %d; the later value wins)"
                        % (key, keys[key]))
        else:
            keys[key] = line

    def funcbody(self, line, method):
        fs = FuncState(self.fs, False)
        fs.line = line
        self.fs = fs
        self.open_block()
        if method:
            self.declare("self", line, True)
        self.expect("(")
        if not self.is_op(")"):
            while True:
                if self.is_op("..."):
                    self.next()
                    fs.vararg = True
                    break
                nm = self.expect_name()
                self.declare(nm, line, True)
                if not self.accept(","):
                    break
        self.expect(")")
        self.stat_list()
        self.expect_match("end", "function", line)
        self.close_block()
        if len(fs.upvals) > 60:
            self.report(line, ERROR, "lua-limit",
                        "function uses %d upvalues (Lua 5.1 limit is 60)" % len(fs.upvals))
        self.fs = fs.parent

    def suffixed(self):
        t = self.tok
        if t.type == "name":
            self.next()
            e = Expr("name", t.line, name=t.val)
            e.var = self.resolve(t.val)
            e.chain = [t.val]
            if e.var is None:
                self.global_reads.append([t.val, t.line])
                e.ridx = len(self.global_reads) - 1
        elif t.type == "op" and t.val == "(":
            self.next()
            self.expr()
            self.expect_match(")", "(", t.line)
            e = Expr("paren", t.line)
        else:
            hint = ""
            if t.type == "kw" and t.val in ("then", "do", "end", "else", "elseif", "until", "in"):
                hint = " (something is missing before '%s': an operand, or a block was closed too early)" % t.val
            self.error("unexpected symbol near '%s'%s" % (self.near(t), hint))
        while True:
            t = self.tok
            if t.type == "op" and t.val == ".":
                self.next()
                n = self.expect_name()
                ne = Expr("index", t.line)
                ne.chain = e.chain + [n]
                e = ne
            elif t.type == "op" and t.val == "[":
                self.next()
                self.expr()
                self.expect("]")
                ne = Expr("index", t.line)
                ne.chain = e.chain + ["[]"]
                e = ne
            elif t.type == "op" and t.val == ":":
                self.next()
                n = self.expect_name()
                args = self.call_args()
                ne = Expr("call", t.line, val=":")
                ne.chain = e.chain + [n]
                ne.args = args
                e = ne
                self.on_call(e, t.line)
            elif (t.type == "op" and t.val in ("(", "{")) or t.type == "str":
                args = self.call_args()
                ne = Expr("call", t.line)
                ne.chain = e.chain
                ne.args = args
                e = ne
                self.on_call(e, t.line)
            else:
                break
        return e

    def on_call(self, e, line):
        self.calls.append((e.chain, line, e.args, e.val == ":"))
        ch = e.chain
        if ch == ["include"] and e.args and e.args[0].kind == "str":
            self.includes.append((e.args[0].val, line))
        if ch and ch[-1] == "Add" and len(e.args) == 1:
            a = e.args[0]
            if a.kind == "call" and not (a.chain and a.chain[-1] in self.wrappers):
                self.report(line, ERROR, "civ-add-called",
                            "Add(%s(...)) CALLS the function and registers its return value. Pass the function itself: "
                            "Add(%s)" % (a.chain[-1] if a.chain else "fn", a.chain[-1] if a.chain else "fn"))
            elif a.kind == "name" and a.var is None and self.fs.parent is None:
                if a.name not in self.global_defs:
                    self.pending_regs.append((line, a.name))

    def call_args(self):
        t = self.tok
        if t.type == "op" and t.val == "(":
            if t.line != self.t[self.i - 1].line:
                self.error("ambiguous syntax (function call x new statement): Lua 5.1 rejects a '(' at the start of "
                           "a line directly after an expression. Put a ';' at the end of the previous statement or "
                           "restructure.", t.line)
            self.next()
            args = []
            if not self.is_op(")"):
                args = self.explist()
            self.expect_match(")", "(", t.line)
            return args
        if t.type == "op" and t.val == "{":
            self.table()
            return [Expr("table", t.line)]
        if t.type == "str":
            self.next()
            return [Expr("str", t.line, val=t.val)]
        self.error("function arguments expected near '%s'" % self.near(t))


# ----------------------------------------------------------------------------
# Lua knowledge tables
# ----------------------------------------------------------------------------
LUA_STD = set("""assert collectgarbage dofile error gcinfo getfenv getmetatable ipairs load loadfile loadstring module
newproxy next pairs pcall print rawequal rawget rawset require select setfenv setmetatable tonumber tostring type unpack
xpcall _G _VERSION arg coroutine debug io math os package string table include""".split())

LUA52_API = {
    "table.unpack": "use the global 'unpack' in Lua 5.1",
    "table.pack": "does not exist in 5.1; use {...} and select('#', ...)",
    "table.move": "does not exist in 5.1",
    "string.pack": "does not exist in 5.1", "string.unpack": "does not exist in 5.1",
    "string.packsize": "does not exist in 5.1",
    "math.type": "does not exist in 5.1 (no integer subtype)", "math.tointeger": "does not exist in 5.1",
    "math.ult": "does not exist in 5.1",
    "coroutine.isyieldable": "does not exist in 5.1", "coroutine.close": "does not exist in 5.1",
    "package.searchers": "5.2+ only", "package.searchpath": "5.2+ only",
    "table.setn": "obsolete in 5.1 and always raises an error; use the # operator",
}
LUA52_GLOBALS = {"rawlen": "5.2+ only", "_ENV": "5.2+ only (use setfenv/getfenv)", "warn": "5.4 only",
                 "utf8": "utf8 library is 5.3+", "bit32": "bit32 library is 5.2 only; Civ 5 (Lua 5.1) has no "
                 "bit library - emulate with arithmetic"}
SANDBOXED = {"io", "package", "debug", "require", "dofile", "loadfile", "module"}
OS_BAD = {"execute", "remove", "rename", "exit", "tmpname", "getenv", "setlocale"}
OS_TIME = {"time", "clock", "date", "difftime"}
FLOAT_FUNCS = {"sin", "cos", "tan", "asin", "acos", "atan", "atan2", "exp", "log", "log10", "pow", "sqrt",
               "sinh", "cosh", "tanh"}
UI_MARKERS = {"ContextPtr", "Controls", "InstanceManager", "UIManager"}
NAMESPACES_DOT = {"Game", "Map", "Locale", "UI", "Network", "Events", "GameEvents", "LuaEvents"}
GAMEPLAY_CLIENT_ONLY = {"Game.GetActivePlayer": "differs on every client",
                        "Game.GetActiveTeam": "differs on every client",
                        "Game.GetActiveTeam": "differs on every client",
                        "Game.IsHotSeat": "client-side"}
MUTATORS = set("""SetGold ChangeGold SetFaith ChangeFaith SetJONSCulture ChangeJONSCulture SetHasPolicy SetHasTech
InitUnit InitCity SetHasPromotion SetDamage ChangeDamage SetMoves ChangeMoves SetExperience ChangeExperience SetLevel
Kill Disband SetPopulation ChangePopulation SetNumRealBuilding SetOwner SetPlotType SetTerrainType SetFeatureType
SetImprovementType SetResourceType JumpToNearestValidPlot SetXY SetFood ChangeFood""".split())
NIL_FUNCS = {"GetCapitalCity": WARNING, "GetPlotCity": WARNING, "GetUnitByID": WARNING, "GetCityByID": WARNING,
             "GetHeadSelectedUnit": WARNING, "GetHeadSelectedCity": WARNING, "GetPlot": INFO,
             "GetPlotByIndex": INFO}
TYPE_RE = re.compile(r"^[A-Z][A-Z0-9]*(_[A-Z0-9]+)+$")
FMT_SPEC = re.compile(r"%(?:[-+ #0]*[0-9]*(?:\.[0-9]+)?)?([A-Za-z%])")


def find_wrappers(toks):
    """Names of functions that RETURN a function, so Add(Wrapper(fn)) is correct.

    Returns {name: is_local}. Recognises 'return function ...' and returning a function defined inside.
    """
    found = {}
    stack = []  # one entry per open block; a dict for function blocks, None for if/do
    for i, t in enumerate(toks):
        if t.type != "kw":
            continue
        if t.val in ("if", "do"):
            stack.append(None)
        elif t.val == "function":
            name, is_local = None, False
            prev = toks[i - 1] if i else None
            if i + 1 < len(toks) and toks[i + 1].type == "name":  # function a.b:c(
                j = i + 1
                while j + 2 < len(toks) and toks[j + 1].val in (".", ":"):
                    j += 2
                name = toks[j].val
                is_local = prev is not None and prev.val == "local"
            elif i >= 2 and prev.val == "=" and toks[i - 2].type == "name":  # a = function(
                name = toks[i - 2].val
                is_local = i >= 3 and toks[i - 3].val == "local"
            stack.append({"name": name, "local": is_local, "inner": set()})
        elif t.val == "end" and stack:
            fn = stack.pop()
            if fn and fn["name"]:
                for outer in reversed(stack):
                    if outer:
                        outer["inner"].add(fn["name"])
                        break
        elif t.val == "return" and i + 1 < len(toks):
            fn = next((f for f in reversed(stack) if f), None)
            nxt = toks[i + 1]
            if fn and fn["name"] and (nxt.val == "function" if nxt.type == "kw" else
                                      nxt.type == "name" and nxt.val in fn["inner"]):
                found[fn["name"]] = fn["local"]
    return found


def find_match(toks, i, open_v, close_v):
    """toks[i] is the opening token; return index of the matching close token (or -1)."""
    depth = 0
    for j in range(i, len(toks)):
        t = toks[j]
        if t.type == "op":
            if t.val == open_v:
                depth += 1
            elif t.val == close_v:
                depth -= 1
                if depth == 0:
                    return j
    return -1


def token_checks(path, toks, parser, parse_ok, rep, ctx):
    def emit(line, sev, code, msg):
        rep.add(path, line, sev, code, msg)

    names_in_file = {t.val for t in toks if t.type == "name"}
    ui = bool(names_in_file & UI_MARKERS)
    gameplay = "GameEvents" in names_in_file and not ui
    kind = "ui" if ui else ("gameplay" if gameplay else "unknown")
    if "GameEvents" in names_in_file and ui:
        emit(1, WARNING, "mp-mixed-context",
             "file uses both GameEvents (game core) and UI objects (Controls/ContextPtr). Keep gameplay logic and UI "
             "in separate Lua files: UI-only objects are nil/inconsistent in the game-core context and can desync "
             "multiplayer games.")
    nd_sev = {"gameplay": ERROR, "unknown": WARNING, "ui": INFO}[kind]
    n = len(toks)

    def op(i, v):
        return 0 <= i < n and toks[i].type == "op" and toks[i].val == v

    paired = ctx.ui_ids.get(os.path.splitext(path)[0].lower())

    for i, t in enumerate(toks):
        # ---- string literal arithmetic
        if t.type == "str" and (op(i + 1, "+") or op(i - 1, "+")):
            if not re.match(r"^\s*-?[0-9.]+\s*$", t.val):
                emit(t.line, WARNING, "lua-string-plus",
                     "'+' used next to a string literal: Lua concatenates with '..' (a '+' tries arithmetic and "
                     "raises \"attempt to perform arithmetic on a string value\")")
        if t.type == "str" and t.val.startswith("TXT_KEY_"):
            ctx.txt_used[t.val].append((path, t.line))
        if t.type == "name" and t.val in ("__pairs", "__ipairs", "__idiv", "__band", "__bor", "__bxor", "__shl",
                                           "__shr", "__bnot", "__close"):
            emit(t.line, WARNING, "lua-not-5.1", "metamethod '%s' is not supported by Lua 5.1" % t.val)
        if t.type == "name" and t.val in ("__len", "__gc") and (op(i + 1, "=") or op(i - 1, ".")):
            emit(t.line, INFO, "lua-not-5.1",
                 "'%s' metamethod is ignored for tables in Lua 5.1 (only works on userdata)" % t.val)
        # ---- nil-returning call chains:  x:GetCapitalCity():Foo()
        if (t.type == "name" and t.val in NIL_FUNCS and i > 0 and toks[i - 1].type == "op"
                and toks[i - 1].val in (".", ":") and op(i + 1, "(")):
            ok_ctx = True
            if t.val in ("GetPlot", "GetPlotByIndex"):
                ok_ctx = i >= 2 and toks[i - 2].val == "Map"
            if ok_ctx:
                close = find_match(toks, i + 1, "(", ")")
                if close > 0 and close + 1 < n and toks[close + 1].type == "op" and toks[close + 1].val in (":", ".", "["):
                    emit(t.line, NIL_FUNCS[t.val], "lua-nil-chain",
                         "%s() can return nil (no capital/city/unit/plot, nothing selected, off-map ...); calling a "
                         "method on its result directly will crash. Store it in a local and check for nil first."
                         % t.val)
        # ---- Players[i].Method()  (needs ':')
        if t.type == "name" and t.val in ("Players", "Teams") and op(i + 1, "["):
            close = find_match(toks, i + 1, "[", "]")
            if close > 0 and op(close + 1, ".") and close + 3 < n and toks[close + 2].type == "name" and op(close + 3, "("):
                emit(t.line, ERROR, "civ-dot-call",
                     "%s[...].%s(...): methods on player/team objects must be called with ':' (%s[...]:%s(...))"
                     % (t.val, toks[close + 2].val, t.val, toks[close + 2].val))
        # ---- dotted chains
        if t.type == "name" and not (i > 0 and toks[i - 1].type == "op" and toks[i - 1].val in (".", ":")):
            names = [t.val]
            j = i
            while op(j + 1, ".") and j + 2 < n and toks[j + 2].type == "name":
                names.append(toks[j + 2].val)
                j += 2
            dotted = ".".join(names)
            after = j + 1
            head = names[0]
            if dotted in LUA52_API:
                emit(t.line, ERROR if dotted == "table.setn" else WARNING, "lua-not-5.1",
                     "%s: %s" % (dotted, LUA52_API[dotted]))
            if head in LUA52_GLOBALS and not (op(i - 1, ".")):
                emit(t.line, WARNING, "lua-not-5.1", "'%s': %s" % (head, LUA52_GLOBALS[head]))
            if dotted == "table.getn":
                emit(t.line, INFO, "lua-deprecated", "table.getn is deprecated; use the # operator")
            if head == "load" and len(names) == 1 and op(after, "(") and after + 1 < n and toks[after + 1].type == "str":
                emit(t.line, ERROR, "lua-not-5.1",
                     "load() with a string only exists in Lua 5.2+; Lua 5.1 uses loadstring(str)")
            if head in SANDBOXED and not (head in ("require", "dofile", "loadfile", "module") and len(names) > 1):
                emit(t.line, WARNING, "civ-sandbox",
                     "'%s' is not available in Civ 5's sandboxed Lua (calling/indexing it will raise an error). "
                     "Use include() for other Lua files and ModUserData for saving data." % head)
            if head == "os" and len(names) > 1:
                if names[1] in OS_BAD:
                    emit(t.line, WARNING, "civ-sandbox", "os.%s is not available in Civ 5's sandboxed Lua" % names[1])
                elif names[1] in OS_TIME:
                    emit(t.line, nd_sev, "mp-nondeterministic",
                         "os.%s() returns a different value on every client/replay: do not use it for game logic in "
                         "multiplayer (desync). Use Game.GetGameTurn() or Game.Rand() based logic." % names[1])
            if dotted in ("math.random", "math.randomseed"):
                emit(t.line, nd_sev, "mp-nondeterministic",
                     "%s is not synchronized between multiplayer clients (OOS/desync). Use Game.Rand(max, \"reason\") "
                     "(or Map.Rand) for anything that affects the game state." % dotted)
            if head == "math" and len(names) > 1 and names[1] in FLOAT_FUNCS and kind != "ui":
                emit(t.line, INFO, "mp-float",
                     "math.%s: floating point results can differ slightly between CPUs/OSes (Win/Mac/Linux clients). "
                     "Round/quantize before using the result in game state." % names[1])
            if dotted in GAMEPLAY_CLIENT_ONLY and kind == "gameplay":
                emit(t.line, ERROR, "mp-active-player",
                     "%s() in gameplay (GameEvents) code: %s, so each client computes something different -> "
                     "multiplayer desync. Use the player/team ID passed into the event instead."
                     % (dotted, GAMEPLAY_CLIENT_ONLY[dotted]))
            if head == "UI" and kind == "gameplay" and len(names) > 1:
                emit(t.line, ERROR, "mp-ui-in-gameplay",
                     "UI.%s in gameplay (GameEvents) code: UI state is per-client (selection, camera ...) -> desync or nil "
                     "error in the game core." % names[1])
            if head == "Locale" and kind == "gameplay":
                emit(t.line, INFO, "mp-locale",
                     "Locale.* returns text in each player's language; never branch on or compare its result in "
                     "gameplay logic (different clients would take different paths).")
            if head in NAMESPACES_DOT and op(after, ":"):
                emit(t.line, WARNING, "civ-colon-call",
                     "'%s:' - %s is a table of static functions; call with '.' (e.g. %s.Func()), not ':'"
                     % (head, head, head))
            if head == "Controls" and len(names) == 3 and op(after, "("):
                emit(t.line, ERROR, "civ-dot-call",
                     "Controls.%s.%s(...): UI control methods must be called with ':' (Controls.%s:%s(...))"
                     % (names[1], names[2], names[1], names[2]))
            if head == "ContextPtr" and len(names) == 2 and op(after, "("):
                emit(t.line, ERROR, "civ-dot-call",
                     "ContextPtr.%s(...): must be called with ':' (ContextPtr:%s(...))" % (names[1], names[1]))
            if head == "Controls" and len(names) >= 2 and paired is not None and names[1] not in paired:
                emit(t.line, WARNING, "civ-controls-missing",
                     "Controls.%s is used here, but no control/instance with ID or Name \"%s\" exists in the paired "
                     "XML file (will be nil -> 'attempt to index a nil value')." % (names[1], names[1]))
            # references to game types
            if head == "GameInfoTypes" and len(names) >= 2 and TYPE_RE.match(names[1]):
                ctx.type_refs.append((path, t.line, None, names[1]))
            elif names == ["GameInfoTypes"] and op(after, "[") and after + 1 < n and toks[after + 1].type == "str" \
                    and TYPE_RE.match(toks[after + 1].val):
                ctx.type_refs.append((path, t.line, None, toks[after + 1].val))
            elif head == "GameInfo" and len(names) == 2 and op(after, "[") and after + 1 < n \
                    and toks[after + 1].type == "str" and TYPE_RE.match(toks[after + 1].val):
                ctx.type_refs.append((path, t.line, names[1], toks[after + 1].val))
            elif head == "GameInfo" and len(names) == 3 and TYPE_RE.match(names[2]):
                ctx.type_refs.append((path, t.line, names[1], names[2]))
        # ---- UI-side state mutation
        if (kind == "ui" and t.type == "name" and t.val in MUTATORS and i > 0 and op(i - 1, ":") and op(i + 1, "(")):
            emit(t.line, WARNING, "mp-ui-state-change",
                 ":%s() in a UI script changes game state on THIS client only -> multiplayer desync (OOS). Use "
                 "Network.Send*/gameplay-side GameEvents/LuaEvents to apply changes through the game core." % t.val)

    if not parse_ok:
        return kind
    # ---- call-based checks from the parser
    for chain, line, args, method in parser.calls:
        if chain in (["Game", "Rand"], ["Map", "Rand"]) and len(args) < 2:
            emit(line, WARNING, "civ-rand-args",
                 "%s.Rand(max, \"description\") expects two arguments (the second is a log string); a missing "
                 "argument raises an error." % chain[0])
        if chain == ["string", "format"] and args and args[0].kind == "str":
            fmt = args[0].val
            specs = [m.group(1) for m in FMT_SPEC.finditer(fmt) if m.group(1) != "%"]
            bad = [s for s in specs if s not in "diouxXeEfgGcqs"]
            if bad:
                emit(line, ERROR, "lua-format-spec", "string.format: invalid conversion '%%%s' for Lua 5.1" % bad[0])
            nargs = len(args) - 1
            last_multi = args[-1].kind in ("call", "vararg") if len(args) > 1 else False
            if nargs < len(specs) and not last_multi:
                emit(line, ERROR, "lua-format-args",
                     "string.format has %d conversion(s) but only %d argument(s) -> runtime error 'bad argument to "
                     "format (no value)'" % (len(specs), nargs))
            elif nargs > len(specs) and not last_multi:
                emit(line, INFO, "lua-format-args",
                     "string.format has %d extra argument(s) that are never used" % (nargs - len(specs)))
    # ---- loops
    for lk, line, info, bs, be in parser.loops:
        body = toks[bs:be]
        if lk in ("while", "repeat"):
            cond = info
            infinite = False
            if lk == "while":
                infinite = (cond.kind == "const" and cond.val == "true") or \
                           (cond.kind == "num" and cond.val not in ("0", "0.0"))
            else:
                infinite = cond.kind == "const" and cond.val in ("false", "nil")
            if infinite and not any(b.type == "kw" and b.val in ("break", "return") for b in body) \
                    and not any(b.type == "name" and b.val == "error" for b in body):
                emit(line, WARNING, "lua-infinite-loop",
                     "'%s' loop with a constant condition and no 'break'/'return' inside: this hangs the game." % lk)
        elif lk == "forin":
            es, ee = info
            head = toks[es:ee]
            it = None
            for k, ht in enumerate(head):
                if ht.type == "name" and ht.val in ("pairs", "ipairs", "next") and k + 1 < len(head) \
                        and head[k + 1].val == "(":
                    it = ht.val
                    cl = find_match(head, k + 1, "(", ")")
                    iterable = "".join(x.val for x in head[k + 2:cl]) if cl > 0 else ""
                    break
            if not it:
                continue
            for k, bt in enumerate(body):
                if bt.type == "name" and bt.val == "table" and k + 3 < len(body) and body[k + 1].val == "." \
                        and body[k + 2].val in ("insert", "remove") and body[k + 3].val == "(":
                    cl = find_match(body, k + 3, "(", ")")
                    inner = body[k + 4:cl] if cl > 0 else []
                    first = []
                    depth = 0
                    for x in inner:
                        if x.type == "op" and x.val in ("(", "[", "{"):
                            depth += 1
                        elif x.type == "op" and x.val in (")", "]", "}"):
                            depth -= 1
                        if x.type == "op" and x.val == "," and depth == 0:
                            break
                        first.append(x.val)
                    if iterable and "".join(first) == iterable:
                        emit(bt.line, WARNING, "lua-modify-iterating",
                             "table.%s on '%s' while iterating it with %s(): elements get skipped / order undefined. "
                             "Iterate backwards with a numeric for, or collect changes and apply them afterwards."
                             % (body[k + 2].val, iterable, it))
            if it in ("pairs", "next") and kind != "ui":
                risky = any(
                    (bt.type == "name" and bt.val == "Rand") or
                    (bt.type == "name" and bt.val in MUTATORS and k > 0 and body[k - 1].val == ":")
                    for k, bt in enumerate(body))
                if risky:
                    emit(line, WARNING, "mp-pairs-order",
                         "pairs() order is not guaranteed to be identical on all clients/platforms, and this loop "
                         "draws random numbers or changes game state -> possible multiplayer desync. Iterate over a "
                         "sorted array of keys (or use ipairs on an array) instead.")
                elif kind == "gameplay":
                    emit(line, INFO, "mp-pairs-order",
                         "pairs() iteration order is unspecified; if the result feeds game state in multiplayer, "
                         "iterate in a deterministic (sorted/array) order.")
    return kind


# ----------------------------------------------------------------------------
# External tools (optional)
# ----------------------------------------------------------------------------
def find_luac():
    for name in ("luac5.1", "luac51", "luac-5.1", "luac"):
        p = shutil.which(name)
        if p:
            try:
                r = subprocess.run([p, "-v"], capture_output=True, text=True, timeout=10)
                if "Lua 5.1" in (r.stdout + r.stderr):
                    return p
            except Exception:
                pass
    return None


CIV_GLOBALS = ["Game", "Map", "Players", "Teams", "GameInfo", "GameInfoTypes", "GameEvents", "Events", "LuaEvents",
               "ContextPtr", "Controls", "UI", "UIManager", "Locale", "Network", "PreGame", "Matchmaking", "Steam",
               "Modding", "ModUserData", "InstanceManager", "include", "Mouse", "Keys", "KeyEvents", "MouseEvents",
               "Cities"]


def find_lupa():
    """Return f(path) -> Lua 5.1 compile error or None, using the optional 'lupa' package."""
    try:
        from lupa.lua51 import LuaRuntime
    except ImportError:
        return None
    check = LuaRuntime(encoding=None).eval(
        b"function(src, name) local f, err = loadstring(src, name) return err end")

    def compile_error(path):
        src = read_bytes(path)
        if src.startswith(b"\xef\xbb\xbf"):
            src = src[3:]
        if src.startswith(b"#"):  # luac skips a leading '#' line; keep line numbers
            src = b"--" + src
        err = check(src, b"@chunk")
        return err.decode("utf-8", "replace") if err else None

    return compile_error


def run_luac(path, rep, luac):
    try:
        r = subprocess.run([luac, "-p", path], capture_output=True, text=True, timeout=30)
    except Exception:
        return
    if r.returncode != 0:
        for ln in (r.stderr or "").splitlines():
            m = re.search(r":(\d+):\s*(.*)$", ln)
            if m:
                rep.add(path, int(m.group(1)), ERROR, "luac-syntax", "luac 5.1: " + m.group(2))


def run_luacheck(path, rep, exe):
    cmd = [exe, "--std", "lua51", "--no-color", "--codes", "--formatter", "plain", "--globals"] + CIV_GLOBALS + [path]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except Exception:
        return
    for ln in (r.stdout or "").splitlines():
        m = re.match(r".*?:(\d+):\d+(?:-\d+)?: \((\w+)\) (.*)$", ln)
        if m:
            code = m.group(2)
            sev = ERROR if code.startswith("E") else (WARNING if code[:2] in ("W1", "W2") else INFO)
            rep.add(path, int(m.group(1)), sev, "luacheck-" + code, m.group(3))


# ----------------------------------------------------------------------------
# Lua driver
# ----------------------------------------------------------------------------
def check_lua(path, rep, ctx, args):
    text, bom = decode_file(path, rep, "lua")
    if bom:
        rep.add(path, 1, INFO, "lua-bom",
                "file starts with a UTF-8 BOM. Plain Lua 5.1 does not skip it (syntax error on line 1 in some loaders); "
                "Civ 5 usually tolerates it - if you get an 'unexpected symbol' on line 1, save without BOM.")

    def emit(line, sev, code, msg):
        rep.add(path, line, sev, code, msg)

    toks, ok = lex_lua(text, emit)
    parser = LuaParser(toks, emit)
    parser.wrappers = ctx.wrappers | set(find_wrappers(toks))
    parse_ok = False
    if ok:
        try:
            parser.parse_chunk()
            parse_ok = True
        except ParseError as e:
            emit(e.line, ERROR, "lua-syntax", e.msg)
    token_checks(path, toks, parser, parse_ok, rep, ctx)
    if parse_ok:
        for name, line, inside in parser.global_writes:
            ctx.lua_defs.add(name)
            if inside:
                emit(line, WARNING, "lua-global-leak",
                     "assignment to undeclared global '%s' inside a function - missing 'local'? Globals are shared "
                     "between scripts (and can collide with other mods) and are a classic source of subtle bugs." % name)
        for r in parser.global_reads:
            if r:
                ctx.lua_reads.append((path, r[1], r[0]))
        for line, name in parser.unresolved_regs:
            ctx.regs.append((path, line, name))
        for name, line in parser.includes:
            ctx.includes.append((path, line, name))
    if args.lupa:
        err = args.lupa(path)
        if err:
            m = re.search(r":(\d+):\s*(.*)$", err, re.S)
            rep.add(path, int(m.group(1)) if m else 1, ERROR, "luac-syntax",
                    "Lua 5.1: " + (m.group(2) if m else err))
    elif args.luac:
        run_luac(path, rep, args.luac)
    if args.luacheck:
        run_luacheck(path, rep, args.luacheck)


# ----------------------------------------------------------------------------
# XML
# ----------------------------------------------------------------------------
class XN:
    __slots__ = ("tag", "attrs", "line", "text", "children", "parent")


def parse_xml(data):
    stack, root = [], [None]
    p = expat.ParserCreate()
    p.buffer_text = True

    def start(name, attrs):
        n = XN()
        n.tag, n.attrs, n.line, n.text, n.children = name, attrs, p.CurrentLineNumber, "", []
        n.parent = stack[-1] if stack else None
        if stack:
            stack[-1].children.append(n)
        else:
            root[0] = n
        stack.append(n)

    def end(name):
        stack.pop()

    def chars(d):
        if stack:
            stack[-1].text += d

    p.StartElementHandler, p.EndElementHandler, p.CharacterDataHandler = start, end, chars
    p.Parse(data, True)
    return root[0]


def load_xml(path, rep, kind="xml"):
    data = read_bytes(path)
    text, _ = decode_file(path, rep, kind)
    m = re.match(r'\s*<\?xml[^>]*encoding=["\']([^"\']+)', text[:300])
    if m and m.group(1).lower() not in ("utf-8", "utf8"):
        rep.add(path, 1, INFO, kind + "-encoding-decl",
                "XML declares encoding '%s'; make sure the file is really saved in that encoding (UTF-8 is safest)."
                % m.group(1))
    if rep.has(path, kind + "-encoding"):
        return None
    try:
        return parse_xml(data)
    except expat.ExpatError as e:
        lines = text.split("\n")
        ln = e.lineno
        src = lines[ln - 1] if 0 < ln <= len(lines) else ""
        msg = expat.ErrorString(e.code)
        hint = ""
        if re.search(r"&(?!(amp|lt|gt|quot|apos|#[0-9]+|#x[0-9a-fA-F]+);)", src):
            hint = " - unescaped '&' found on this line; write &amp; (also &lt; for '<')"
        elif "mismatched" in msg:
            hint = " - a tag is not closed/nested correctly (check the line above and the opening tag it refers to)"
        elif "no element found" in msg or "unclosed" in msg:
            hint = " - the file ends before all elements were closed"
        elif "junk after document element" in msg:
            hint = " - more than one root element; Civ 5 XML needs a single <GameData> root"
        elif "invalid token" in msg and "<" in src[max(e.offset - 3, 0):e.offset + 3]:
            hint = " - a literal '<' inside text must be written &lt;"
        rep.add(path, ln, ERROR, kind + "-syntax", "XML not well-formed: %s (column %d)%s" % (msg, e.offset + 1, hint))
        return None


def check_markup(rep, path, line, text, ctx_label="text"):
    if not text:
        return
    opens = len(re.findall(r"\[COLOR[_A-Za-z0-9]*\]", text))
    ends = text.count("[ENDCOLOR]")
    if opens != ends:
        rep.add(path, line, WARNING, "txt-color-balance",
                "%s has %d [COLOR_...] tag(s) but %d [ENDCOLOR]: the colour will bleed into following text"
                % (ctx_label, opens, ends))
    if text.count("[") != text.count("]"):
        rep.add(path, line, WARNING, "txt-bracket-balance",
                "%s has unbalanced '[' / ']' (tags like [NEWLINE], [ICON_FOOD] must be closed)" % ctx_label)


class Db:
    """Scratch SQLite DB used for syntax checking / optional schema validation."""

    def __init__(self):
        self.conn = sqlite3.connect(":memory:")
        self.have_schema = False
        self.has_data = False

    def load(self, path, rep=None):
        if path.lower().endswith((".db", ".sqlite", ".sqlite3")):
            src = sqlite3.connect(path)
            src.backup(self.conn)
            src.close()
            self.has_data = True
        else:
            with open(path, "r", encoding="utf-8-sig", errors="replace") as f:
                self.conn.executescript(f.read())
        self.have_schema = True

    def columns(self, table):
        try:
            rows = self.conn.execute('PRAGMA table_info("%s")' % table.replace('"', "")).fetchall()
        except sqlite3.Error:
            return {}
        return {r[1].lower(): (r[1], (r[2] or "").upper()) for r in rows}


def check_xml(path, rep, ctx, db):
    root = load_xml(path, rep)
    if root is None:
        return
    ctx.xml_roots[path] = root.tag
    ctx.xml_nodes[path] = root
    if root.tag == "GameData":
        check_gamedata(path, root, rep, ctx, db)
    elif root.tag == "Context":
        check_context(path, root, rep, ctx)


def check_gamedata(path, root, rep, ctx, db):
    for tbl in root.children:
        if tbl.tag == "Table":
            nm = tbl.attrs.get("name", "")
            ctx.xml_tables[nm.lower()] = {c.attrs.get("name", "").lower() for c in tbl.children if c.tag == "Column"}
    for tbl in root.children:
        tname = tbl.tag
        if tname == "Table":
            continue
        is_lang = tname.lower().startswith("language_")
        cols = db.columns(tname) if db.have_schema else {}
        xml_cols = ctx.xml_tables.get(tname.lower())
        if db.have_schema and not cols and xml_cols is None:
            rep.add(path, tbl.line, ERROR, "xml-unknown-table",
                    "table '%s' does not exist in the schema (typo, or the table is created by another mod?)" % tname)
        if not tbl.children:
            rep.add(path, tbl.line, INFO, "xml-empty-table", "<%s> contains no rows" % tname)
        for row in tbl.children:
            tag = row.tag
            if tag in ("Row", "Replace"):
                check_row(path, tname, row, tag, is_lang, cols, xml_cols, rep, ctx, db)
            elif tag == "Update":
                kids = {c.tag: c for c in row.children}
                if "Where" not in kids or "Set" not in kids:
                    rep.add(path, row.line, ERROR, "xml-update-structure",
                            "<Update> in <%s> needs both a <Where .../> and a <Set .../> child" % tname)
                    continue
                if not kids["Where"].attrs and not kids["Where"].children:
                    rep.add(path, row.line, WARNING, "xml-update-all",
                            "<Where/> has no conditions: this updates EVERY row of %s" % tname)
                if not kids["Set"].attrs and not kids["Set"].children:
                    rep.add(path, row.line, WARNING, "xml-update-empty", "<Set/> sets nothing")
                for part in (kids["Where"], kids["Set"]):
                    for k in list(part.attrs) + [c.tag for c in part.children]:
                        if cols and k.lower() not in cols:
                            rep.add(path, part.line, ERROR, "xml-unknown-column",
                                    "table %s has no column '%s'" % (tname, k))
            elif tag == "Delete":
                if not row.attrs and not row.children:
                    rep.add(path, row.line, WARNING, "xml-delete-all",
                            "<Delete/> without conditions removes EVERY row of %s" % tname)
            else:
                rep.add(path, row.line, WARNING, "xml-unknown-element",
                        "unexpected element <%s> inside <%s> (expected <Row>, <Replace>, <Update> or <Delete>)"
                        % (tag, tname))


def check_row(path, tname, row, tag, is_lang, cols, xml_cols, rep, ctx, db):
    colnames = [(k, v, row.line) for k, v in row.attrs.items()]
    seen = {}
    for c in row.children:
        if c.children:
            rep.add(path, c.line, WARNING, "xml-nested-column",
                    "column <%s> contains child elements; column values must be plain text" % c.tag)
        colnames.append((c.tag, c.text.strip(), c.line))
    if not colnames:
        rep.add(path, row.line, WARNING, "xml-empty-row", "empty <%s/> in <%s>" % (tag, tname))
        return
    for k, v, ln in colnames:
        lk = k.lower()
        if lk in seen:
            rep.add(path, ln, WARNING, "xml-dup-column",
                    "column '%s' is given more than once in this row (first on line %d)" % (k, seen[lk]))
        seen[lk] = ln
        if cols and lk not in cols:
            rep.add(path, ln, ERROR, "xml-unknown-column", "table %s has no column '%s'" % (tname, k))
        elif xml_cols and lk not in xml_cols:
            rep.add(path, ln, ERROR, "xml-unknown-column", "table %s (created in XML) has no column '%s'" % (tname, k))
        if lk == "type":
            if not v:
                rep.add(path, ln, ERROR, "xml-empty-type", "empty <Type> in %s" % tname)
            else:
                if re.search(r"\s", v):
                    rep.add(path, ln, WARNING, "xml-type-space", "Type '%s' contains whitespace" % v)
                if tag == "Row":
                    ctx.type_defs[(tname.lower(), v)].append((path, ln))
        if lk == "tag" and is_lang and v:
            if re.search(r"\s", v):
                rep.add(path, ln, WARNING, "txt-tag-space", "text tag '%s' contains whitespace" % v)
            ctx.txt_defined[v].append((path, ln))
        elif v.startswith("TXT_KEY_") and not (is_lang and lk == "tag"):
            ctx.txt_used[v].append((path, ln))
        if is_lang and lk == "text":
            check_markup(rep, path, ln, v, "text '%s'" % (seen.get("tag") and "" or ""))


def check_context(path, root, rep, ctx):
    all_ids = set()

    def walk(node, scope):
        for ch in node.children:
            sc = scope
            if ch.tag == "Instance":
                sc = set()
                nm = ch.attrs.get("Name")
                if nm:
                    all_ids.add(nm)
            if ch.tag == "LuaContext" and ch.attrs.get("FileName"):
                ctx.lua_contexts.append((path, ch.line, ch.attrs["FileName"]))
            idv = ch.attrs.get("ID")
            if idv:
                if idv in sc:
                    rep.add(path, ch.line, WARNING, "xml-dup-id",
                            "duplicate control ID '%s' in the same scope: Controls.%s can only reach one of them"
                            % (idv, idv))
                sc.add(idv)
                all_ids.add(idv)
            walk(ch, sc)

    walk(root, set())
    ctx.ui_ids[os.path.splitext(path)[0].lower()] = all_ids


# ----------------------------------------------------------------------------
# SQL
# ----------------------------------------------------------------------------
SQL_TOK = re.compile(r"""(?P<ws>\s+)|(?P<lc>--[^\n]*)|(?P<bc>/\*.*?\*/)|(?P<str>'(?:[^']|'')*')|(?P<dq>"(?:[^"]|"")*")
|(?P<bt>`[^`]*`)|(?P<br>\[[^\]]*\])|(?P<num>[0-9]+(?:\.[0-9]*)?(?:[eE][+-]?[0-9]+)?|\.[0-9]+)
|(?P<word>[A-Za-z_][A-Za-z0-9_$]*)|(?P<p>.)""", re.S | re.X)
STok = namedtuple("STok", "kind text pos")

NEW_SQLITE = [
    (("DROP", "COLUMN"), "ALTER TABLE ... DROP COLUMN"), (("RENAME", "COLUMN"), "ALTER TABLE ... RENAME COLUMN"),
    (("RETURNING",), "RETURNING clause"), (("OVER",), "window functions (OVER)"),
    (("STRICT",), "STRICT tables"), (("GENERATED",), "generated columns"),
    (("IIF",), "iif()"), (("FILTER",), "aggregate FILTER clause"),
]


def sql_tokens(s):
    out = []
    for m in SQL_TOK.finditer(s):
        out.append(STok(m.lastgroup, m.group(0), m.start()))
    return out


def split_sql(text):
    stmts, start, i = [], 0, 0
    while True:
        j = text.find(";", i)
        if j < 0:
            break
        cand = text[start:j + 1]
        if sqlite3.complete_statement(cand):
            stmts.append((start, cand))
            start = j + 1
        i = j + 1
    return stmts, text[start:]


def unquote(v):
    v = v.strip()
    if len(v) >= 2 and v[0] == "'" and v[-1] == "'":
        return v[1:-1].replace("''", "'")
    if len(v) >= 2 and v[0] in "\"`[" and v[-1] in "\"`]":
        return v[1:-1]
    return v


def parse_insert(sig):
    def up(k):
        return sig[k].text.upper() if 0 <= k < len(sig) else ""

    if up(0) not in ("INSERT", "REPLACE"):
        return None
    mode, i = up(0), 1
    if up(i) == "OR":
        mode += " OR " + up(i + 1)
        i += 2
    if up(i) != "INTO":
        return None
    i += 1
    if i >= len(sig):
        return None
    table = unquote(sig[i].text)
    i += 1
    if up(i) == ".":
        table = unquote(sig[i + 1].text) if i + 1 < len(sig) else table
        i += 2
    cols = None
    if up(i) == "(":
        j, cols = i + 1, []
        while j < len(sig) and sig[j].text != ")":
            if sig[j].text != ",":
                cols.append(unquote(sig[j].text))
            j += 1
        i = j + 1
    info = {"table": table, "cols": cols, "tuples": None, "mode": mode}
    if up(i) != "VALUES":
        return info
    i += 1
    tuples = []
    while i < len(sig) and sig[i].text == "(" and sig[i].kind == "p":
        depth, cur, vals, j = 0, [], [], i
        while j < len(sig):
            tk = sig[j]
            if tk.kind == "p" and tk.text == "(":
                depth += 1
                if depth > 1:
                    cur.append(tk.text)
            elif tk.kind == "p" and tk.text == ")":
                depth -= 1
                if depth == 0:
                    break
                cur.append(tk.text)
            elif tk.kind == "p" and tk.text == "," and depth == 1:
                vals.append("".join(cur))
                cur = []
            else:
                cur.append(tk.text)
            j += 1
        vals.append("".join(cur))
        tuples.append(vals)
        i = j + 1
        if i < len(sig) and sig[i].text == ",":
            i += 1
        else:
            break
    info["tuples"] = tuples
    return info


def check_sql(path, rep, ctx, db):
    text, _ = decode_file(path, rep, "sql")
    stmts, rest = split_sql(text)
    ctx.sql_stmts[path] = []

    def line_of(pos):
        return text.count("\n", 0, pos) + 1

    for start, stmt in stmts:
        toks = sql_tokens(stmt)
        sig = [t for t in toks if t.kind not in ("ws", "lc", "bc")]
        if not sig or (len(sig) == 1 and sig[0].text == ";"):
            continue
        line0 = line_of(start + sig[0].pos)
        ctx.sql_stmts[path].append((stmt, line0))
        first = sig[0].text.upper()
        # ---- real syntax check through SQLite
        try:
            if first in ("CREATE", "ALTER"):
                db.conn.execute(stmt)
            else:
                db.conn.execute("EXPLAIN " + stmt)
        except sqlite3.Error as e:
            msg = str(e)
            low = msg.lower()
            ln = line0
            m = re.search(r'near "(.*?)"', msg, re.S)
            if m and m.group(1) in stmt:
                ln = line_of(start + stmt.index(m.group(1)))
            if any(k in low for k in ("syntax error", "unrecognized token", "incomplete input", "unterminated")):
                hint = ""
                if re.search(r"[A-Za-z]'[A-Za-z]", stmt):
                    hint = " (possible unescaped apostrophe inside a string - double it: 'it''s')"
                rep.add(path, ln, ERROR, "sql-syntax", "SQL syntax error: %s%s" % (msg, hint))
            elif "no such table" in low or "no such column" in low:
                if db.have_schema:
                    rep.add(path, ln, ERROR, "sql-unknown-ref", msg + " (not in schema)")
                else:
                    rep.add(path, ln, INFO, "sql-unresolved",
                            msg + " (fine if it is a base-game table/column; pass --schema to verify)")
            elif "already exists" in low:
                rep.add(path, ln, WARNING, "sql-exists", msg + " (add IF NOT EXISTS or remove the duplicate)")
            elif re.search(r"has \d+ columns? but \d+ values?|\d+ values? for \d+ columns?", low):
                rep.add(path, ln, ERROR, "sql-column-count", msg)
            else:
                rep.add(path, ln, WARNING, "sql-error", msg)
        words = [t.text.upper() for t in sig if t.kind == "word"]
        # ---- UPDATE / DELETE without WHERE
        if first in ("UPDATE", "DELETE") and "WHERE" not in words:
            rep.add(path, line0, WARNING, "sql-no-where",
                    "%s without WHERE affects EVERY row of the table - intended?" % first)
        # ---- double quoted values
        if first not in ("CREATE", "ALTER", "DROP", "PRAGMA") and any(t.kind == "dq" for t in sig):
            rep.add(path, line0, WARNING, "sql-double-quotes",
                    "double-quoted token: in SQL, text values must use single quotes ('X'); \"X\" is an "
                    "identifier and only works by accident in some SQLite builds")
        # ---- features newer than Civ 5's SQLite
        for pat, label in NEW_SQLITE:
            for k in range(len(words) - len(pat) + 1):
                if tuple(words[k:k + len(pat)]) == pat:
                    rep.add(path, line0, WARNING, "sql-too-new",
                            "%s is not supported by the very old SQLite bundled with Civ 5" % label)
                    break
        if first == "WITH":
            rep.add(path, line0, WARNING, "sql-too-new", "WITH (common table expressions) is not supported by the "
                    "very old SQLite bundled with Civ 5")
        for k in range(len(words) - 2):
            if words[k] == "ON" and words[k + 1] == "CONFLICT" and "DO" in words[k + 2:k + 8]:
                rep.add(path, line0, WARNING, "sql-too-new", "UPSERT (ON CONFLICT ... DO) is not supported by the "
                        "very old SQLite bundled with Civ 5; use INSERT OR REPLACE")
                break
        # ---- INSERT specifics
        ins = parse_insert(sig)
        if ins:
            table, cols, tuples = ins["table"], ins["cols"], ins["tuples"]
            is_lang = table.lower().startswith("language_")
            known = db.columns(table) if db.have_schema else {}
            if cols is not None and known:
                for c in cols:
                    if c.lower() not in known:
                        rep.add(path, line0, ERROR, "sql-unknown-column", "table %s has no column '%s'" % (table, c))
            if tuples is not None:
                if cols is None:
                    rep.add(path, line0, INFO, "sql-insert-no-cols",
                            "INSERT INTO %s without a column list depends on the table's column order; list the "
                            "columns explicitly" % table)
                    if known:
                        for tp in tuples:
                            if len(tp) != len(known):
                                rep.add(path, line0, ERROR, "sql-column-count",
                                        "%s has %d columns but %d values are given" % (table, len(known), len(tp)))
                else:
                    for k, tp in enumerate(tuples, 1):
                        if len(tp) != len(cols):
                            rep.add(path, line_of(start + sig[0].pos), ERROR, "sql-column-count",
                                    "INSERT INTO %s lists %d column(s) but value tuple #%d has %d value(s)"
                                    % (table, len(cols), k, len(tp)))
                lc = [c.lower() for c in cols] if cols else []
                if cols and ins["mode"] == "INSERT":
                    for key in ("type", "tag"):
                        if key in lc:
                            idx = lc.index(key)
                            for tp in tuples:
                                if idx < len(tp):
                                    v = unquote(tp[idx])
                                    if key == "type":
                                        ctx.type_defs[(table.lower(), v)].append((path, line0))
                                    elif is_lang:
                                        ctx.txt_defined[v].append((path, line0))
                if cols and is_lang and "text" in lc:
                    idx = lc.index("text")
                    for tp in tuples:
                        if idx < len(tp):
                            check_markup(rep, path, line0, unquote(tp[idx]), "text")
                if cols and is_lang and "tag" in lc:
                    idx = lc.index("tag")
                    for tp in tuples:
                        if idx < len(tp) and re.search(r"\s", unquote(tp[idx])):
                            rep.add(path, line0, WARNING, "txt-tag-space", "text tag '%s' contains whitespace"
                                    % unquote(tp[idx]))
            if not is_lang:
                for t in sig:
                    if t.kind == "str" and t.text.startswith("'TXT_KEY_"):
                        ctx.txt_used[unquote(t.text)].append((path, line0))
        else:
            for t in sig:
                if t.kind == "str" and t.text.startswith("'TXT_KEY_"):
                    ctx.txt_used[unquote(t.text)].append((path, line0))
    # ---- trailing text
    rtoks = [t for t in sql_tokens(rest) if t.kind not in ("ws", "lc", "bc")]
    if rtoks:
        ln = line_of(len(text) - len(rest) + rtoks[0].pos)
        if any(t.kind == "p" and t.text == "'" for t in rtoks):
            rep.add(path, ln, ERROR, "sql-unterminated",
                    "unterminated string literal (single quotes inside text must be doubled: 'it''s'); "
                    "everything after this point is not parsed")
        elif sqlite3.complete_statement(rest + ";"):
            ctx.sql_stmts[path].append((rest + ";", ln))
            rep.add(path, ln, INFO, "sql-no-semicolon", "last statement is not terminated with ';'")
        else:
            rep.add(path, ln, ERROR, "sql-incomplete", "incomplete SQL statement at end of file")


# ----------------------------------------------------------------------------
# .modinfo
# ----------------------------------------------------------------------------
GUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def child(node, tag):
    for c in node.children:
        if c.tag.lower() == tag.lower():
            return c
    return None


def check_modinfo(path, rep, ctx):
    root = load_xml(path, rep, "modinfo")
    if root is None:
        return
    base = os.path.dirname(path)
    if root.tag != "Mod":
        rep.add(path, root.line, ERROR, "mod-root", "root element must be <Mod>, found <%s>" % root.tag)
        return
    mid = root.attrs.get("id", "")
    if not GUID_RE.match(mid):
        rep.add(path, root.line, ERROR, "mod-id", "Mod id '%s' is not a GUID (xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx)" % mid)
    if not re.match(r"^[0-9]+$", root.attrs.get("version", "")):
        rep.add(path, root.line, ERROR, "mod-version", "Mod version '%s' must be a whole number"
                % root.attrs.get("version", ""))
    props = child(root, "Properties")
    pv = {}
    if props is None:
        rep.add(path, root.line, ERROR, "mod-properties", "missing <Properties> block")
    else:
        pv = {c.tag: c.text.strip() for c in props.children}
        if not pv.get("Name"):
            rep.add(path, props.line, WARNING, "mod-name", "<Name> is missing/empty")
        for k in ("AffectsSavedGames", "SupportsSinglePlayer", "SupportsMultiplayer", "SupportsHotSeat",
                  "HideSetupScreen", "ReloadAudioSystem", "ReloadLandmarkSystem", "ReloadStrategicViewSystem",
                  "ReloadUnitSystem"):
            if k in pv and pv[k] not in ("0", "1"):
                rep.add(path, props.line, WARNING, "mod-flag", "<%s> should be 0 or 1 (found '%s')" % (k, pv[k]))
    disk = {}
    for p in ctx.discovered:
        if p.lower().endswith((".lua", ".xml", ".sql")) and os.path.dirname(p).startswith(base):
            disk[os.path.relpath(p, base).replace(os.sep, "/").lower()] = p
    listed = {}
    files = child(root, "Files")
    if files is None:
        rep.add(path, root.line, WARNING, "mod-files", "no <Files> block: the mod ships no files")
    else:
        for f in files.children:
            nm = f.text.strip().replace("\\", "/")
            key = nm.lower()
            imp = f.attrs.get("import", "0")
            if key in listed:
                rep.add(path, f.line, WARNING, "mod-dup-file", "file '%s' is listed twice" % nm)
            listed[key] = (f, imp, nm)
            full = os.path.join(base, nm.replace("/", os.sep))
            if key not in disk and not os.path.exists(full):
                rep.add(path, f.line, ERROR, "mod-missing-file", "listed file '%s' does not exist next to the .modinfo" % nm)
            elif os.path.exists(full) and os.path.basename(full) not in os.listdir(os.path.dirname(full)):
                rep.add(path, f.line, WARNING, "mod-case",
                        "'%s' differs in letter case from the file on disk - this breaks on case-sensitive systems" % nm)
            if key.endswith(".lua") and imp != "1":
                rep.add(path, f.line, WARNING, "mod-lua-import",
                        "Lua file '%s' is not set to import=\"1\" (ImportIntoVFS); Lua files normally must be imported "
                        "into the VFS or the game can't load/include them." % nm)
            elif key.endswith(".xml") and imp != "1" and ctx.xml_roots.get(disk.get(key, "")) == "Context":
                rep.add(path, f.line, WARNING, "mod-ui-import",
                        "UI XML file '%s' must have import=\"1\" (ImportIntoVFS)" % nm)
        for key, p in disk.items():
            if key not in listed and key != os.path.basename(path).lower():
                rep.add(path, files.line, WARNING, "mod-unlisted-file",
                        "'%s' exists in the mod folder but is not listed in <Files>; it will not be packaged/loaded"
                        % os.path.relpath(p, base).replace(os.sep, "/"))
    referenced = set()
    has_db_action = False
    actions = child(root, "Actions")
    if actions is not None:
        for act in actions.children:
            for a in act.children:
                nm = a.text.strip().replace("\\", "/")
                if not nm:
                    continue
                referenced.add(nm.lower())
                if a.tag == "UpdateDatabase":
                    has_db_action = True
                    full = disk.get(nm.lower())
                    if full:
                        ctx.db_order.append(full)
                if nm.lower() not in listed:
                    rep.add(path, a.line, ERROR, "mod-action-file",
                            "<%s>%s</%s> refers to a file that is not listed in <Files>" % (a.tag, nm, a.tag))
    eps = child(root, "EntryPoints")
    if eps is not None:
        for ep in eps.children:
            fn = ep.attrs.get("file", "").replace("\\", "/")
            if fn:
                referenced.add(fn.lower())
                if fn.lower() not in listed:
                    rep.add(path, ep.line, ERROR, "mod-entry-file",
                            "EntryPoint file '%s' is not listed in <Files>" % fn)
    for key, (f, imp, nm) in listed.items():
        full = disk.get(key)
        if key.endswith(".sql") or (key.endswith(".xml") and ctx.xml_roots.get(full) == "GameData"):
            if key not in referenced:
                rep.add(path, f.line, WARNING, "mod-unreferenced-file",
                        "database file '%s' is listed in <Files> but no <UpdateDatabase> action loads it - its "
                        "changes will never be applied" % nm)
    if pv.get("AffectsSavedGames") == "0" and pv.get("SupportsMultiplayer", "1") != "0":
        if has_db_action or ctx.gameplay_lua:
            rep.add(path, props.line if props is not None else root.line, WARNING, "mp-affects-saved-games",
                    "AffectsSavedGames=0 but the mod changes the database / runs gameplay Lua. In multiplayer this "
                    "lets players join without the mod (or load saves without it) -> desync. Gameplay mods "
                    "normally need AffectsSavedGames=1.")
    ctx.modinfo_seen = True


# ----------------------------------------------------------------------------
# cross-file checks, simulation, driver
# ----------------------------------------------------------------------------
class Ctx:
    def __init__(self):
        self.discovered = []
        self.lua_defs = set()
        self.lua_reads = []
        self.regs = []
        self.includes = []
        self.txt_used = defaultdict(list)
        self.txt_defined = defaultdict(list)
        self.type_defs = defaultdict(list)
        self.type_refs = []
        self.ui_ids = {}
        self.xml_roots = {}
        self.xml_nodes = {}
        self.xml_tables = {}
        self.sql_stmts = {}
        self.lua_contexts = []
        self.db_order = []
        self.gameplay_lua = False
        self.modinfo_seen = False


def cross_checks(rep, ctx, args, db, lua_files):
    stems = {os.path.splitext(os.path.basename(p))[0].lower() for p in lua_files}
    for path, line, name in ctx.includes:
        base = os.path.basename(name.replace("\\", "/"))
        base = base[:-4] if base.lower().endswith(".lua") else base
        if base.lower() not in stems:
            rep.add(path, line, INFO, "lua-include-unresolved",
                    "include(\"%s\") is not a file of this mod (fine if it is a base-game file)" % name)
    for path, line, name in ctx.lua_contexts:
        base = name[:-4] if name.lower().endswith(".lua") else name
        if base.lower() not in stems:
            rep.add(path, line, INFO, "xml-luacontext-unresolved",
                    "LuaContext FileName=\"%s\" is not a Lua file of this mod (fine if it is a base-game file)" % name)
    for path, line, name in ctx.regs:
        if name not in ctx.lua_defs and name not in LUA_STD:
            rep.add(path, line, WARNING, "civ-handler-undefined",
                    "handler '%s' passed to Add() is never defined anywhere in this mod (it is nil)" % name)
    for path, line, name in ctx.lua_reads:
        if name in LUA_STD or name in ctx.lua_defs or name[0].isupper() or name == "self":
            continue
        rep.add(path, line, INFO, "lua-undefined-global",
                "global '%s' is read but never assigned in this mod (typo? or defined by a base-game include)" % name)
    for key, locs in ctx.type_defs.items():
        if len(locs) > 1:
            first = locs[0]
            for p, l in locs[1:]:
                rep.add(p, l, ERROR, "dup-type",
                        "%s Type '%s' is already inserted at %s:%d - a duplicate INSERT violates the UNIQUE constraint "
                        "and the database update fails" % (key[0], key[1], os.path.basename(first[0]), first[1]))
    for tag, locs in ctx.txt_defined.items():
        if len(locs) > 1:
            first = locs[0]
            for p, l in locs[1:]:
                rep.add(p, l, WARNING, "dup-txt-tag", "text tag '%s' is also defined at %s:%d"
                        % (tag, os.path.basename(first[0]), first[1]))
    for tag, locs in ctx.txt_used.items():
        if tag not in ctx.txt_defined:
            p, l = locs[0]
            rep.add(p, l, INFO, "txt-undefined",
                    "%s is used but not defined in this mod's text (fine if it is a base-game key)" % tag)
    if db.has_data:
        known_all, known_tbl = set(), defaultdict(set)
        for (tname,) in db.conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall():
            cols = db.columns(tname)
            if "type" in cols:
                try:
                    for (v,) in db.conn.execute('SELECT "Type" FROM "%s"' % tname):
                        if isinstance(v, str):
                            known_all.add(v)
                            known_tbl[tname.lower()].add(v)
                except sqlite3.Error:
                    pass
        for (t, v), _ in ctx.type_defs.items():
            known_all.add(v)
            known_tbl[t].add(v)
        for path, line, tbl, val in ctx.type_refs:
            ok = val in known_tbl.get(tbl.lower(), set()) if tbl and tbl.lower() in known_tbl else val in known_all
            if not ok:
                rep.add(path, line, WARNING, "civ-unknown-type",
                        "'%s' is neither in the base database nor defined by this mod: the lookup returns nil/-1 at "
                        "runtime." % val)


def sim_value(ctype, text, keep):
    v = text if keep else text.strip()
    if "BOOL" in ctype:
        lv = v.lower()
        if lv in ("true", "1"):
            return 1
        if lv in ("false", "0"):
            return 0
    return v


def simulate(rep, ctx, args, order):
    sim = Db()
    sim.load(args.schema)
    sim.conn.execute("PRAGMA foreign_keys = ON")

    def run(path, line, sql, params=()):
        try:
            sim.conn.execute(sql, params)
        except sqlite3.Error as e:
            sev = WARNING if "FOREIGN KEY" in str(e).upper() else ERROR
            rep.add(path, line, sev, "sim-error", "applying this to the database fails: %s" % e)

    for path in order:
        if path in ctx.sql_stmts:
            for stmt, line in ctx.sql_stmts[path]:
                run(path, line, stmt)
        elif path in ctx.xml_nodes and ctx.xml_roots.get(path) == "GameData":
            for tbl in ctx.xml_nodes[path].children:
                if tbl.tag == "Table":
                    continue
                cols = sim.columns(tbl.tag)
                if not cols:
                    continue
                for row in tbl.children:
                    if row.tag in ("Row", "Replace"):
                        items = list(row.attrs.items()) + [(c.tag, c.text) for c in row.children]
                        items = [(k, v) for k, v in items if k.lower() in cols]
                        if not items:
                            continue
                        vals = [sim_value(cols[k.lower()][1], v, k.lower() == "text") for k, v in items]
                        verb = "INSERT OR REPLACE" if row.tag == "Replace" else "INSERT"
                        sql = '%s INTO "%s" (%s) VALUES (%s)' % (
                            verb, tbl.tag, ",".join('"%s"' % k for k, _ in items), ",".join("?" * len(items)))
                        run(path, row.line, sql, vals)
                    elif row.tag in ("Update", "Delete"):
                        if row.tag == "Update":
                            where = next((c for c in row.children if c.tag == "Where"), None)
                            setn = next((c for c in row.children if c.tag == "Set"), None)
                            if where is None or setn is None:
                                continue
                            wi = list(where.attrs.items()) + [(c.tag, c.text) for c in where.children]
                            si = list(setn.attrs.items()) + [(c.tag, c.text) for c in setn.children]
                        else:
                            wi = list(row.attrs.items()) + [(c.tag, c.text) for c in row.children]
                            si = []
                        if any(k.lower() not in cols for k, _ in wi + si) or (row.tag == "Update" and not si):
                            continue
                        params = [sim_value(cols[k.lower()][1], v, False) for k, v in si] + \
                                 [sim_value(cols[k.lower()][1], v, False) for k, v in wi]
                        wsql = " AND ".join('"%s" = ?' % k for k, _ in wi) or "1"
                        if row.tag == "Update":
                            sql = 'UPDATE "%s" SET %s WHERE %s' % (tbl.tag, ",".join('"%s" = ?' % k for k, _ in si), wsql)
                        else:
                            sql = 'DELETE FROM "%s" WHERE %s' % (tbl.tag, wsql)
                        run(path, row.line, sql, params)
    try:
        bad = sim.conn.execute("PRAGMA foreign_key_check").fetchall()
        if bad:
            rep.add(ctx.discovered[0] if ctx.discovered else "", 1, WARNING, "sim-fk",
                    "after applying the mod, %d row(s) violate foreign keys (e.g. table %s)" % (len(bad), bad[0][0]))
    except sqlite3.Error:
        pass


# ----------------------------------------------------------------------------
# text report (most important problems first)
# ----------------------------------------------------------------------------
# Lower rank = more important. Severity always wins; the rank orders issue types
# *within* a severity level so the things that break the mod come first.
CATEGORY_NAMES = {
    0: "Breaks loading / parsing (mod or file will not load)",
    1: "Likely crash or wrong behaviour at runtime",
    2: "Multiplayer / out-of-sync (OOS) risks",
    3: "Bad or missing references, data problems",
    4: "Style, cleanup and hints",
}

RANK_EXACT = {
    # 0 - the mod / a file will not load
    "lua-syntax": 0, "luac-syntax": 0, "lua-limit": 0, "xml-syntax": 0,
    "sql-syntax": 0, "sql-unterminated": 0, "sql-incomplete": 0, "sql-error": 0,
    "sql-column-count": 0, "sql-too-new": 0, "sim-error": 0,
    "xml-update-structure": 0, "mod-root": 0, "mod-id": 0, "mod-version": 0,
    "mod-properties": 0, "mod-files": 0, "mod-entry-file": 0, "mod-missing-file": 0,
    "mod-action-file": 0, "lua-bom": 3,
    # 1 - runtime crash / wrong behaviour
    "civ-sandbox": 1, "civ-handler-undefined": 1, "civ-handler-order": 1, "civ-add-called": 1,
    "civ-dot-call": 1, "civ-colon-call": 1, "civ-rand-args": 1, "civ-controls-missing": 1,
    "civ-unknown-type": 1, "lua-undefined-global": 1, "lua-nil-chain": 1, "lua-infinite-loop": 1,
    "lua-modify-iterating": 1, "lua-format-args": 1, "lua-format-spec": 1, "lua-string-plus": 1,
    "lua-dup-key": 1, "lua-deprecated": 1, "lua-global-leak": 1,
    # 2 - multiplayer
    "mp-active-player": 2, "mp-ui-in-gameplay": 2, "mp-ui-state-change": 2, "mp-mixed-context": 2,
    "mp-nondeterministic": 2, "mp-affects-saved-games": 2, "mp-pairs-order": 2, "mp-float": 2,
    "mp-locale": 2,
    # 3 - references / data
    "xml-unknown-table": 3, "xml-unknown-column": 3, "xml-unknown-element": 3, "xml-empty-type": 3,
    "xml-dup-id": 3, "xml-dup-column": 3, "xml-nested-column": 3, "xml-luacontext-unresolved": 3,
    "sql-unknown-ref": 3, "sql-unknown-column": 3, "sql-unresolved": 3, "sql-insert-no-cols": 3,
    "sql-no-where": 3, "xml-update-all": 3, "xml-delete-all": 3, "dup-type": 3, "dup-txt-tag": 3,
    "txt-undefined": 3, "lua-include-unresolved": 3, "sim-fk": 3, "mod-lua-import": 3,
    "mod-ui-import": 3, "mod-unlisted-file": 3, "mod-dup-file": 3, "mod-case": 3,
}


def code_rank(code, sev=None):
    if code == "lua-not-5.1":  # ERROR = syntax Lua 5.1 cannot parse; lower severities = 5.2+ APIs that fail at runtime
        return 0 if sev == ERROR else 1
    if code in RANK_EXACT:
        return RANK_EXACT[code]
    if code.endswith("-encoding") or code.endswith("-syntax"):
        return 0
    if code.startswith("mp-"):
        return 2
    if code.startswith(("mod-", "sql-", "xml-", "sim-", "dup-")):
        return 3
    return 4


def write_text_report(path, shown, counts, files, root, args, nlua, nxml, nsql, nmod):
    """Write the report to `path`; most important problems first."""
    rel = lambda p: os.path.relpath(p, root) if p else "(mod)"
    W = []
    bar = "=" * 78
    W += [bar, "CIV 5 MOD LINT REPORT", bar,
          "Generated : " + datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
          "Scanned   : " + root,
          "Files     : %d (%d lua, %d xml, %d sql, %d modinfo)" % (len(files), nlua, nxml, nsql, nmod),
          "Showing   : %s and above" % args.min_severity.upper(),
          "Totals    : %d error(s), %d warning(s), %d info" % (counts[ERROR], counts[WARNING], counts[INFO]),
          ""]
    if not shown:
        W += ["No issues found.", ""]
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(W))
        return

    # group: severity -> code -> issues
    groups = defaultdict(lambda: defaultdict(list))
    for i in shown:
        groups[i.sev][i.code].append(i)

    def ordered_codes(sev):
        return sorted(groups[sev], key=lambda c: (code_rank(c, sev), -len(groups[sev][c]), c))

    # --- overview table
    W += ["OVERVIEW - issue types, most important first", "-" * 78]
    W.append("  %-8s %5s  %s" % ("SEVERITY", "COUNT", "ISSUE TYPE"))
    for sev in (ERROR, WARNING, INFO):
        for code in ordered_codes(sev):
            W.append("  %-8s %5d  %s" % (SEV_NAME[sev], len(groups[sev][code]), code))
    W.append("")

    # --- top files
    per_file = defaultdict(lambda: [0, 0, 0])
    for i in shown:
        per_file[i.path][ERROR - i.sev] += 1
    worst = sorted(per_file.items(), key=lambda kv: (-kv[1][0], -kv[1][1], -kv[1][2], kv[0]))
    worst = [w for w in worst if w[1][0] or w[1][1]][:10]
    if worst:
        W += ["FILES WITH THE MOST PROBLEMS", "-" * 78]
        for p, (e, w, n) in worst:
            W.append("  %3d error(s) %3d warning(s)  %s" % (e, w, rel(p)))
        W.append("")

    # --- detail, by severity then category then code
    titles = {ERROR: "ERRORS - fix these first", WARNING: "WARNINGS", INFO: "INFO / HINTS"}
    for sev in (ERROR, WARNING, INFO):
        if not groups[sev]:
            continue
        total = sum(len(v) for v in groups[sev].values())
        W += [bar, "%s (%d)" % (titles[sev], total), bar]
        last_cat = None
        for code in ordered_codes(sev):
            cat = code_rank(code, sev)
            if cat != last_cat:
                W += ["", ">> " + CATEGORY_NAMES[cat]]
                last_cat = cat
            items = sorted(groups[sev][code], key=lambda i: (i.path, i.line))
            W += ["", "  [%s]  x%d" % (code, len(items))]
            for i in items:
                W.append("    %s:%s  %s" % (rel(i.path), i.line, i.msg))
        W.append("")

    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(W).rstrip() + "\n")


SKIP_DIRS = {"node_modules", "__pycache__", "obj", "bin"}
EXTS = (".lua", ".xml", ".sql", ".modinfo")


def discover(paths):
    out = []
    for p in paths:
        if os.path.isfile(p):
            out.append(os.path.abspath(p))
            continue
        for dp, dn, fn in os.walk(p):
            dn[:] = sorted(d for d in dn if not d.startswith(".") and d.lower() not in SKIP_DIRS)
            for f in sorted(fn):
                if f.lower().endswith(EXTS):
                    out.append(os.path.abspath(os.path.join(dp, f)))
    return sorted(set(out))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Static checker for Civ 5 mods (Lua 5.1 / XML / SQL / .modinfo).")
    ap.add_argument("paths", nargs="*", default=["."], help="mod folder(s) or file(s) (default: current directory)")
    ap.add_argument("--min-severity", choices=["info", "warning", "error"], default="warning",
                    help="lowest severity to show (default: warning)")
    ap.add_argument("--errors-only", action="store_true",
                    help="report only errors (no warnings or info); same as --min-severity error")
    ap.add_argument("--fail-on", choices=["error", "warning"], default="error", help="exit code 1 threshold")
    ap.add_argument("--schema", help="base-game schema: a .sql file with CREATE TABLE statements, or a .db file "
                    "(e.g. a copy of the game's cache database) to validate tables/columns/types against")
    ap.add_argument("--simulate", action="store_true",
                    help="apply the mod's SQL/XML to a copy of the --schema database and report constraint errors")
    ap.add_argument("--ignore", nargs="*", default=[], metavar="CODE", help="issue codes to suppress")
    ap.add_argument("--json", action="store_true", help="machine-readable output (printed to stdout)")
    ap.add_argument("-o", "--output", default="civ5_error_report.txt", metavar="FILE",
                    help="text report file, most important errors first (default: civ5_error_report.txt)")
    ap.add_argument("--no-report", action="store_true", help="do not write the text report file")
    ap.add_argument("--console", action="store_true",
                    help="also print the full per-file issue list to the console")
    ap.add_argument("--no-external", action="store_true", help="do not use lupa or luac 5.1 even if installed")
    ap.add_argument("--luacheck", action="store_true", help="also run luacheck (std lua51) if installed")
    ap.add_argument("--no-color", action="store_true")
    args = ap.parse_args(argv)
    if args.errors_only:
        args.min_severity = "error"

    files = discover(args.paths)
    if not files:
        print("No .lua/.xml/.sql/.modinfo files found.")
        return 0
    first = os.path.abspath(args.paths[0])
    root = first if os.path.isdir(first) else os.path.dirname(first)

    rep = Report(args.ignore)
    ctx = Ctx()
    ctx.discovered = files
    ctx.wrappers = set()  # non-local function-returning functions, shared between files
    args.lupa = None if args.no_external else find_lupa()
    args.luac = None if args.no_external or args.lupa else find_luac()
    exe = shutil.which("luacheck") if args.luacheck else None
    if args.luacheck and not exe:
        print("note: --luacheck requested but 'luacheck' was not found in PATH", file=sys.stderr)
    args.luacheck = exe

    db = Db()
    if args.schema:
        try:
            db.load(args.schema)
        except Exception as e:  # noqa
            print("Could not load schema %s: %s" % (args.schema, e), file=sys.stderr)
            return 2
    if args.simulate and not (args.schema and args.schema.lower().endswith((".db", ".sqlite", ".sqlite3"))):
        print("note: --simulate needs --schema pointing at a populated .db file", file=sys.stderr)
        args.simulate = False

    lua = [f for f in files if f.lower().endswith(".lua")]
    xmls = [f for f in files if f.lower().endswith(".xml")]
    sqls = [f for f in files if f.lower().endswith(".sql")]
    mods = [f for f in files if f.lower().endswith(".modinfo")]

    for f in sqls:
        check_sql(f, rep, ctx, db)
    for f in xmls:
        check_xml(f, rep, ctx, db)
    for f in lua:
        try:
            src = read_bytes(f).decode("utf-8-sig", "ignore")
            if "GameEvents" in src:
                ctx.gameplay_lua = True
            found = find_wrappers(lex_lua(src, lambda *a: None)[0])
            ctx.wrappers.update(n for n, is_local in found.items() if not is_local)
        except OSError:
            pass
        check_lua(f, rep, ctx, args)
    for f in mods:
        check_modinfo(f, rep, ctx)
    cross_checks(rep, ctx, args, db, lua)
    if args.simulate:
        order = list(ctx.db_order) + [f for f in sqls + xmls if f not in ctx.db_order]
        simulate(rep, ctx, args, order)

    minsev = SEV_BY_NAME[args.min_severity]
    shown = [i for i in rep.items if i.sev >= minsev]
    shown.sort(key=lambda i: (i.path, i.line, -i.sev))
    counts = {ERROR: 0, WARNING: 0, INFO: 0}
    for i in shown:
        counts[i.sev] += 1

    if not args.no_report:
        try:
            write_text_report(args.output, shown, counts, files, root, args,
                              len(lua), len(xmls), len(sqls), len(mods))
        except OSError as e:
            print("Could not write report %s: %s" % (args.output, e), file=sys.stderr)
            args.no_report = True

    if args.json:
        print(json.dumps([dict(file=os.path.relpath(i.path, root) if i.path else "", line=i.line,
                               severity=SEV_NAME[i.sev], code=i.code, message=i.msg)
                          for i in sorted(shown, key=lambda i: (-i.sev, code_rank(i.code, i.sev), i.path, i.line))],
                         indent=2))
    else:
        color = sys.stdout.isatty() and not args.no_color
        cc = {ERROR: "\033[31m", WARNING: "\033[33m", INFO: "\033[36m"}
        reset, bold = ("\033[0m", "\033[1m") if color else ("", "")
        if args.console:
            cur = None
            for i in shown:
                if i.path != cur:
                    cur = i.path
                    print("\n%s%s%s" % (bold, os.path.relpath(i.path, root) if i.path else "(mod)", reset))
                tag = SEV_NAME[i.sev]
                print("  %5d  %s%-7s%s [%s] %s" % (i.line, cc[i.sev] if color else "", tag, reset, i.code, i.msg))
            print()
        print("Checked %d file(s): %d lua, %d xml, %d sql, %d modinfo.  %d error(s), %d warning(s), %d info."
              % (len(files), len(lua), len(xmls), len(sqls), len(mods), counts[ERROR], counts[WARNING], counts[INFO]))
        if args.lupa or args.luac:
            print("(also cross-checked Lua syntax with %s)"
                  % ("Lua 5.1 via lupa" if args.lupa else os.path.basename(args.luac)))
        elif not args.no_external:
            print("note: no Lua 5.1 compiler found; for a real syntax check run: pip install lupa")
        if not args.no_report:
            print("Report written to: %s" % os.path.abspath(args.output))
        if minsev > INFO:
            print("Use --min-severity info to also see low-priority hints.")
    threshold = ERROR if args.fail_on == "error" else WARNING
    return 1 if any(i.sev >= threshold for i in shown) else 0


if __name__ == "__main__":
    sys.exit(main())
