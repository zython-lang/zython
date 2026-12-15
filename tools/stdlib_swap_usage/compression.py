import compression
import compression._common._streams as s
import io
print(s.BUFFER_SIZE, hasattr(s, "BaseStream"), hasattr(s, "DecompressReader"))
r = s.DecompressReader
print(r.__name__, issubclass(r, io.RawIOBase), issubclass(s.BaseStream, io.RawIOBase))
import compression.bz2, compression.gzip, compression.zlib
print(hasattr(compression.bz2, "BZ2File"), hasattr(compression.gzip, "GzipFile"), hasattr(compression.zlib, "compress"))
