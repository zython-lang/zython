"""A chess move generator on a 0x88 board: pseudo-legal moves for every
piece, castling, en passant, promotion, legality by king safety, FEN
parsing, SAN-like move names, and perft counts against known values.
"""
WHITE, BLACK = 0, 1
PIECES = "PNBRQK"
N, S, E, W = -16, 16, 1, -1
KNIGHT = (-33, -31, -18, -14, 14, 18, 31, 33)
BISHOP = (-17, -15, 15, 17)
ROOK = (-16, -1, 1, 16)
KING = BISHOP + ROOK

START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
KIWIPETE = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"


def sq(name):
    return (8 - int(name[1])) * 16 + "abcdefgh".index(name[0])


def name(s):
    return "abcdefgh"[s & 7] + str(8 - (s >> 4))


class Board:
    def __init__(self, fen):
        parts = fen.split()
        self.board = [None] * 128
        rank = 0
        file = 0
        for ch in parts[0]:
            if ch == "/":
                rank += 1
                file = 0
            elif ch.isdigit():
                file += int(ch)
            else:
                color = WHITE if ch.isupper() else BLACK
                self.board[rank * 16 + file] = (color, ch.upper())
                file += 1
        self.side = WHITE if parts[1] == "w" else BLACK
        self.castle = set(parts[2]) - {"-"}
        self.ep = None if parts[3] == "-" else sq(parts[3])
        self.halfmove = int(parts[4])
        self.fullmove = int(parts[5])

    def king(self, color):
        for s in range(128):
            if not s & 0x88 and self.board[s] == (color, "K"):
                return s
        return -1

    def attacked(self, s, by):
        b = self.board
        pawn_dirs = (17, 15) if by == WHITE else (-17, -15)
        for d in pawn_dirs:
            t = s + d
            if not t & 0x88 and b[t] == (by, "P"):
                return True
        for d in KNIGHT:
            t = s + d
            if not t & 0x88 and b[t] == (by, "N"):
                return True
        for d in KING:
            t = s + d
            if not t & 0x88 and b[t] == (by, "K"):
                return True
        for dirs, kinds in ((BISHOP, ("B", "Q")), (ROOK, ("R", "Q"))):
            for d in dirs:
                t = s + d
                while not t & 0x88:
                    p = b[t]
                    if p is not None:
                        if p[0] == by and p[1] in kinds:
                            return True
                        break
                    t += d
        return False

    def pseudo_moves(self):
        moves = []
        b = self.board
        us, them = self.side, 1 - self.side
        forward = N if us == WHITE else S
        start_rank = 6 if us == WHITE else 1
        promo_rank = 0 if us == WHITE else 7
        for s in range(128):
            if s & 0x88:
                continue
            p = b[s]
            if p is None or p[0] != us:
                continue
            kind = p[1]
            if kind == "P":
                t = s + forward
                if not t & 0x88 and b[t] is None:
                    if t >> 4 == promo_rank:
                        moves += [(s, t, q) for q in "QRBN"]
                    else:
                        moves.append((s, t, None))
                        t2 = t + forward
                        if s >> 4 == start_rank and b[t2] is None:
                            moves.append((s, t2, None))
                for d in (forward - 1, forward + 1):
                    t = s + d
                    if t & 0x88:
                        continue
                    if (b[t] is not None and b[t][0] == them) or t == self.ep:
                        if t >> 4 == promo_rank:
                            moves += [(s, t, q) for q in "QRBN"]
                        else:
                            moves.append((s, t, None))
            elif kind in "NK":
                for d in (KNIGHT if kind == "N" else KING):
                    t = s + d
                    if not t & 0x88 and (b[t] is None or b[t][0] == them):
                        moves.append((s, t, None))
            else:
                dirs = BISHOP if kind == "B" else ROOK if kind == "R" else KING
                for d in dirs:
                    t = s + d
                    while not t & 0x88:
                        if b[t] is None:
                            moves.append((s, t, None))
                        else:
                            if b[t][0] == them:
                                moves.append((s, t, None))
                            break
                        t += d
        # Castling.
        home = 7 * 16 if us == WHITE else 0
        k_side, q_side = ("K", "Q") if us == WHITE else ("k", "q")
        if b[home + 4] == (us, "K") and not self.attacked(home + 4, them):
            if k_side in self.castle and b[home + 5] is None and b[home + 6] is None and not self.attacked(home + 5, them):
                moves.append((home + 4, home + 6, None))
            if q_side in self.castle and b[home + 3] is None and b[home + 2] is None and b[home + 1] is None and not self.attacked(home + 3, them):
                moves.append((home + 4, home + 2, None))
        return moves

    def make(self, move):
        s, t, promo = move
        b = self.board
        undo = (move, b[t], self.ep, set(self.castle), self.halfmove)
        piece = b[s]
        us = self.side
        if piece[1] == "P" and t == self.ep:
            b[t + (S if us == WHITE else N)] = None
        b[t] = (us, promo) if promo else piece
        b[s] = None
        if piece[1] == "K" and abs(t - s) == 2:
            rook_from, rook_to = (t + 1, t - 1) if t > s else (t - 2, t + 1)
            b[rook_to] = b[rook_from]
            b[rook_from] = None
        self.ep = (s + t) // 2 if piece[1] == "P" and abs(t - s) == 32 else None
        for corner, right in ((sq("a1"), "Q"), (sq("h1"), "K"), (sq("a8"), "q"), (sq("h8"), "k"), (sq("e1"), "KQ"), (sq("e8"), "kq")):
            if s == corner or t == corner:
                self.castle -= set(right)
        self.halfmove = 0 if piece[1] == "P" or undo[1] else self.halfmove + 1
        self.side = 1 - us
        return undo

    def unmake(self, undo):
        move, captured, ep, castle, halfmove = undo
        s, t, promo = move
        b = self.board
        self.side = 1 - self.side
        us = self.side
        piece = (us, "P") if promo else b[t]
        b[s] = piece
        b[t] = captured
        if piece[1] == "P" and t == ep:
            b[t + (S if us == WHITE else N)] = (1 - us, "P")
        if piece[1] == "K" and abs(t - s) == 2:
            rook_from, rook_to = (t + 1, t - 1) if t > s else (t - 2, t + 1)
            b[rook_from] = b[rook_to]
            b[rook_to] = None
        self.ep, self.castle, self.halfmove = ep, castle, halfmove

    def legal_moves(self):
        out = []
        us = self.side
        for m in self.pseudo_moves():
            undo = self.make(m)
            if not self.attacked(self.king(us), 1 - us):
                out.append(m)
            self.unmake(undo)
        return out

    def perft(self, depth):
        if depth == 0:
            return 1
        moves = self.legal_moves()
        if depth == 1:
            return len(moves)
        total = 0
        for m in moves:
            undo = self.make(m)
            total += self.perft(depth - 1)
            self.unmake(undo)
        return total

    def san(self, move):
        s, t, promo = move
        piece = self.board[s][1]
        capture = self.board[t] is not None or (piece == "P" and t == self.ep)
        if piece == "K" and abs(t - s) == 2:
            return "O-O" if t > s else "O-O-O"
        prefix = "" if piece == "P" else piece
        if piece == "P" and capture:
            prefix = name(s)[0]
        text = prefix + ("x" if capture else "") + name(t) + (f"={promo}" if promo else "")
        undo = self.make(move)
        if self.attacked(self.king(self.side), 1 - self.side):
            text += "#" if not self.legal_moves() else "+"
        self.unmake(undo)
        return text

    def ascii(self):
        rows = []
        for r in range(8):
            row = ""
            for f in range(8):
                p = self.board[r * 16 + f]
                row += "." if p is None else (p[1] if p[0] == WHITE else p[1].lower())
            rows.append(row)
        return "\n".join(rows)


def main():
    board = Board(START)
    print(board.ascii())
    for depth, expected in [(1, 20), (2, 400), (3, 8902)]:
        n = board.perft(depth)
        print(f"start perft({depth}) = {n} {'ok' if n == expected else 'WRONG ' + str(expected)}")
    kiwi = Board(KIWIPETE)
    for depth, expected in [(1, 48), (2, 2039)]:
        n = kiwi.perft(depth)
        print(f"kiwipete perft({depth}) = {n} {'ok' if n == expected else 'WRONG ' + str(expected)}")
    names = sorted(kiwi.san(m) for m in kiwi.legal_moves())
    print("kiwipete moves:", " ".join(names))
    mate = Board("6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1")
    print("mating moves:", [mate.san(m) for m in mate.legal_moves() if mate.san(m).endswith("#")])
    ep = Board("8/8/8/3pP3/8/8/8/k6K w - d6 0 1")
    print("en passant:", sorted(ep.san(m) for m in ep.legal_moves() if ep.board[m[0]][1] == "P"))
    promo = Board("8/P6k/8/8/8/8/8/7K w - - 0 1")
    print("promotions:", sorted(promo.san(m) for m in promo.legal_moves() if m[2]))


if __name__ == "__main__":
    main()
