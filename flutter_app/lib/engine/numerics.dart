// The arithmetic speakers.py gets from numpy, scipy and OpenBLAS, spelled out operation by operation
// so the Dart port adds, multiplies and rounds in the same order and gets the same doubles.
//
// What each replica copies (checked bit for bit against the desktop's Python on an x86-64 laptop):
//  * pairwiseSum: numpy's add.reduce along a contiguous axis (identity 0, then pairwise blocks of 8).
//    A reduction down axis 0 of a 2-D array is a plain running sum in numpy; callers do that inline.
//  * fma: one correctly rounded multiply-add (Boldo & Melquiond, rounding to odd), as the FMA
//    instructions OpenBLAS uses. Dart has no fma of its own.
//  * ddotHaswell: numpy's vector.dot(vector) = OpenBLAS ddot (Haswell kernel: 4 x 4 FMA lanes).
//  * matmulT: numpy's (m, K) @ (k, K).T = OpenBLAS dgemm (one FMA accumulator per entry, K in order).
//  * cosineDistances: scipy pdist(metric="cosine") (compiled two lanes wide).
//  * linkageAverage, fclusterDistance, fclusterMaxclust: scipy.cluster.hierarchy 1.18 (nn_chain,
//    label, cluster_monocrit, cluster_maxclust_monocrit), including its cluster numbering.
import 'dart:math' as math;
import 'dart:typed_data';

/// numpy's sum of a[start, start + n) (add.reduce: starts from 0, then the pairwise sum).
double pairwiseSum(List<double> a, [int start = 0, int? count]) => 0.0 + _pw(a, start, count ?? a.length - start);

double _pw(List<double> a, int s, int n) {
  if (n < 8) {
    var res = 0.0;
    for (var i = 0; i < n; i++) {
      res += a[s + i];
    }
    return res;
  }
  if (n <= 128) {
    var r0 = a[s], r1 = a[s + 1], r2 = a[s + 2], r3 = a[s + 3];
    var r4 = a[s + 4], r5 = a[s + 5], r6 = a[s + 6], r7 = a[s + 7];
    var i = 8;
    for (; i < n - (n % 8); i += 8) {
      r0 += a[s + i];
      r1 += a[s + i + 1];
      r2 += a[s + i + 2];
      r3 += a[s + i + 3];
      r4 += a[s + i + 4];
      r5 += a[s + i + 5];
      r6 += a[s + i + 6];
      r7 += a[s + i + 7];
    }
    var res = ((r0 + r1) + (r2 + r3)) + ((r4 + r5) + (r6 + r7));
    for (; i < n; i++) {
      res += a[s + i];
    }
    return res;
  }
  var n2 = n ~/ 2;
  n2 -= n2 % 8;
  return _pw(a, s, n2) + _pw(a, s + n2, n - n2);
}

final _f = Float64List(1);
final _i = Int64List.view(_f.buffer);

/// a * b + c with a single rounding, as an FMA instruction gives (finite, normal-range inputs).
double fma(double a, double b, double c) {
  const split = 134217729.0; // 2^27 + 1
  final p = a * b;
  var t = split * a;
  final ah = t - (t - a), al = a - ah;
  t = split * b;
  final bh = t - (t - b), bl = b - bh;
  final pl = ((ah * bh - p) + ah * bl + al * bh) + al * bl; // a * b == p + pl exactly
  final th = c + p; // c + p == th + tl exactly
  final bb = th - c;
  final tl = (c - (th - bb)) + (p - bb);
  var v = tl + pl; // rounded to odd below
  final vb = v - tl;
  final ve = (tl - (v - vb)) + (pl - vb);
  if (ve != 0) {
    _f[0] = v;
    final bits = _i[0];
    if (bits & 1 == 0) {
      _i[0] = (ve > 0) == (v > 0) ? bits + 1 : bits - 1;
      v = _f[0];
    }
  }
  return th + v;
}

/// numpy x.dot(y) for float64 vectors: OpenBLAS ddot, Haswell kernel (16 at a time in 4 x 4 FMA lanes).
double ddotHaswell(List<double> x, List<double> y) {
  final n = x.length, n1 = n & -16;
  final acc = Float64List(16); // acc[4 * register + lane]
  for (var i = 0; i < n1; i += 16) {
    for (var k = 0; k < 16; k++) {
      acc[k] = fma(x[i + k], y[i + k], acc[k]);
    }
  }
  final f = Float64List(8); // each register folded: lanes 0+2, 1+3
  for (var r = 0; r < 4; r++) {
    f[2 * r] = acc[4 * r] + acc[4 * r + 2];
    f[2 * r + 1] = acc[4 * r + 1] + acc[4 * r + 3];
  }
  final p0 = f[0] + f[2], p1 = f[1] + f[3], q0 = f[4] + f[6], q1 = f[5] + f[7];
  var dot = (p0 + q0) + (p1 + q1);
  for (var i = n1; i < n; i++) {
    dot += y[i] * x[i];
  }
  return dot;
}

/// numpy a @ c.T as single-threaded OpenBLAS (Haswell dgemm) computes it: each entry one FMA running
/// sum over K, except that when a has an odd number of rows its last row meets c's rows four at a time
/// in the 4x1 kernel, which keeps four interleaved sums. Multi-threaded OpenBLAS gives each thread a
/// block of rows, and every odd-sized block ends that way, so the desktop's own last bits depend on
/// its core count; a one-column product (gemv) is also summed differently. Neither changes a speaker:
/// they move a similarity by about 1e-16, and a single column always wins.
List<Float64List> matmulT(List<Float64List> a, List<Float64List> c) {
  final four = a.length.isOdd ? c.length - c.length % 4 : 0;
  return [
    for (var i = 0; i < a.length; i++)
      Float64List.fromList([
        for (var j = 0; j < c.length; j++)
          i == a.length - 1 && j < four ? _fmaDot4(a[i], c[j]) : _fmaDot(a[i], c[j]),
      ]),
  ];
}

double _fmaDot(Float64List x, Float64List y) {
  var s = 0.0;
  for (var k = 0; k < x.length; k++) {
    s = fma(x[k], y[k], s);
  }
  return s;
}

/// The 4x1 kernel: K in eights, k-th product into sum k % 4; leftovers into the first sum.
double _fmaDot4(Float64List x, Float64List y) {
  final r = Float64List(4);
  final k8 = x.length & -8;
  for (var k = 0; k < k8; k++) {
    r[k & 3] = fma(x[k], y[k], r[k & 3]);
  }
  for (var k = k8; k < x.length; k++) {
    r[0] = fma(x[k], y[k], r[0]);
  }
  return (r[0] + r[1]) + (r[2] + r[3]);
}

/// scipy pdist(x, "cosine"), condensed (row i against every later row j).
Float64List cosineDistances(List<Float64List> x) {
  final n = x.length;
  final norms = Float64List(n);
  for (var i = 0; i < n; i++) {
    norms[i] = math.sqrt(_dot2(x[i], x[i]));
  }
  final out = Float64List(n * (n - 1) ~/ 2);
  var k = 0;
  for (var i = 0; i < n; i++) {
    final u = x[i];
    for (var j = i + 1; j < n; j++) {
      var cosine = _dot2(u, x[j]) / (norms[i] * norms[j]);
      if (cosine.abs() > 1.0) cosine = cosine < 0 ? -1.0 : 1.0;
      out[k++] = 1.0 - cosine;
    }
  }
  return out;
}

/// scipy's dot product as compiled: even and odd elements summed separately, then together.
double _dot2(Float64List u, Float64List v) {
  final n = u.length;
  var s0 = 0.0, s1 = 0.0;
  var i = 0;
  for (; i + 1 < n; i += 2) {
    s0 += u[i] * v[i];
    s1 += u[i + 1] * v[i + 1];
  }
  var s = s0 + s1;
  if (i < n) s += u[i] * v[i];
  return s;
}

int _condensed(int n, int i, int j) {
  if (i > j) (i, j) = (j, i);
  return n * i - (i * (i + 1) ~/ 2) + (j - i - 1);
}

/// scipy linkage(method="average") on a condensed distance matrix: rows [a, b, distance, size].
List<Float64List> linkageAverage(Float64List dists, int n) {
  final z = List.generate(n - 1, (_) => Float64List(4));
  final d = Float64List.fromList(dists);
  final size = Int32List(n)..fillRange(0, n, 1);
  final chain = Int32List(n);
  var chainLength = 0;
  var y = 0;
  for (var k = 0; k < n - 1; k++) {
    if (chainLength == 0) {
      chainLength = 1;
      for (var i = 0; i < n; i++) {
        if (size[i] > 0) {
          chain[0] = i;
          break;
        }
      }
    }
    int x;
    double currentMin;
    while (true) {
      x = chain[chainLength - 1];
      if (chainLength > 1) {
        y = chain[chainLength - 2];
        currentMin = d[_condensed(n, x, y)];
      } else {
        currentMin = double.infinity;
      }
      for (var i = 0; i < n; i++) {
        if (size[i] == 0 || x == i) continue;
        final dist = d[_condensed(n, x, i)];
        if (dist < currentMin) {
          currentMin = dist;
          y = i;
        }
      }
      if (chainLength > 1 && y == chain[chainLength - 2]) break;
      chain[chainLength] = y;
      chainLength++;
    }
    chainLength -= 2;
    if (x > y) (x, y) = (y, x);
    final nx = size[x], ny = size[y];
    z[k]
      ..[0] = x.toDouble()
      ..[1] = y.toDouble()
      ..[2] = currentMin
      ..[3] = (nx + ny).toDouble();
    size[x] = 0;
    size[y] = nx + ny;
    for (var i = 0; i < n; i++) {
      final ni = size[i];
      if (ni == 0 || i == y) continue;
      final dxi = d[_condensed(n, i, x)], dyi = d[_condensed(n, i, y)];
      d[_condensed(n, i, y)] = (nx * dxi + ny * dyi) / (nx + ny);
    }
  }
  // np.argsort(kind="mergesort") is stable: equal distances keep their merge order.
  final order = List.generate(n - 1, (i) => i);
  order.sort((p, q) {
    final a = z[p][2], b = z[q][2];
    if (a < b) return -1;
    if (b < a) return 1;
    return p - q;
  });
  final sorted = [for (final i in order) z[i]];
  _label(sorted, n);
  return sorted;
}

void _label(List<Float64List> z, int n) {
  final parent = Int32List.fromList(List.generate(2 * n - 1, (i) => i));
  final size = Int32List(2 * n - 1)..fillRange(0, 2 * n - 1, 1);
  var next = n;
  int find(int x) {
    var p = x;
    while (parent[x] != x) {
      x = parent[x];
    }
    while (parent[p] != x) {
      final up = parent[p];
      parent[p] = x;
      p = up;
    }
    return x;
  }

  for (final row in z) {
    final xr = find(row[0].toInt()), yr = find(row[1].toInt());
    if (xr < yr) {
      row[0] = xr.toDouble();
      row[1] = yr.toDouble();
    } else {
      row[0] = yr.toDouble();
      row[1] = xr.toDouble();
    }
    parent[xr] = next;
    parent[yr] = next;
    final s = size[xr] + size[yr];
    size[next] = s;
    next++;
    row[3] = s.toDouble();
  }
}

Float64List _maxDists(List<Float64List> z, int n) {
  final md = Float64List(n - 1);
  final node = Int32List(n);
  final visited = Uint8List(2 * n - 1);
  var k = 0;
  node[0] = 2 * n - 2;
  while (k >= 0) {
    final root = node[k] - n;
    final lc = z[root][0].toInt(), rc = z[root][1].toInt();
    if (lc >= n && visited[lc] == 0) {
      visited[lc] = 1;
      node[++k] = lc;
      continue;
    }
    if (rc >= n && visited[rc] == 0) {
      visited[rc] = 1;
      node[++k] = rc;
      continue;
    }
    var maxDist = z[root][2];
    if (lc >= n && md[lc - n] > maxDist) maxDist = md[lc - n];
    if (rc >= n && md[rc - n] > maxDist) maxDist = md[rc - n];
    md[root] = maxDist;
    k--;
  }
  return md;
}

Int32List _monocrit(List<Float64List> z, Float64List mc, double cutoff, int n) {
  final t = Int32List(n);
  final node = Int32List(n);
  final visited = Uint8List(2 * n - 1);
  var k = 0, nCluster = 0, leader = -1;
  node[0] = 2 * n - 2;
  while (k >= 0) {
    final root = node[k] - n;
    final lc = z[root][0].toInt(), rc = z[root][1].toInt();
    if (leader == -1 && mc[root] <= cutoff) {
      leader = root;
      nCluster++;
    }
    if (lc >= n && visited[lc] == 0) {
      visited[lc] = 1;
      node[++k] = lc;
      continue;
    }
    if (rc >= n && visited[rc] == 0) {
      visited[rc] = 1;
      node[++k] = rc;
      continue;
    }
    if (lc < n) {
      if (leader == -1) nCluster++;
      t[lc] = nCluster;
    }
    if (rc < n) {
      if (leader == -1) nCluster++;
      t[rc] = nCluster;
    }
    if (leader == root) leader = -1;
    k--;
  }
  return t;
}

/// scipy fcluster(z, cutoff, criterion="distance"): cluster numbers from 1, scipy's numbering.
Int32List fclusterDistance(List<Float64List> z, int n, double cutoff) =>
    _monocrit(z, _maxDists(z, n), cutoff, n);

/// scipy fcluster(z, maxClusters, criterion="maxclust").
Int32List fclusterMaxclust(List<Float64List> z, int n, int maxClusters) {
  if (maxClusters >= n) return Int32List.fromList(List.generate(n, (i) => i + 1));
  final mc = _maxDists(z, n);
  final node = Int32List(n);
  final visited = Uint8List(2 * n - 1);
  var lower = -1, upper = n - 1;
  while (upper - lower > 1) {
    final i = (lower + upper) >> 1;
    final thresh = mc[i];
    visited.fillRange(0, visited.length, 0);
    var nc = 0, k = 0;
    node[0] = 2 * n - 2;
    while (k >= 0) {
      final root = node[k] - n;
      final lc = z[root][0].toInt(), rc = z[root][1].toInt();
      if (mc[root] <= thresh) {
        nc++;
        if (nc > maxClusters) break;
        k--;
        visited[lc] = 1;
        visited[rc] = 1;
        continue;
      }
      if (visited[lc] == 0) {
        visited[lc] = 1;
        if (lc >= n) {
          node[++k] = lc;
          continue;
        }
        nc++;
        if (nc > maxClusters) break;
      }
      if (visited[rc] == 0) {
        visited[rc] = 1;
        if (rc >= n) {
          node[++k] = rc;
          continue;
        }
        nc++;
        if (nc > maxClusters) break;
      }
      k--;
    }
    if (nc > maxClusters) {
      lower = i;
    } else {
      upper = i;
    }
  }
  return _monocrit(z, mc, mc[upper], n);
}

/// numpy searchsorted(arr, keys, side="left") as numpy 2.5 does it: a fixed-length halving search per
/// key. Which probes it makes matters, because word mid-times are not always in order (a word can
/// start a hair before the previous one ends), and then other searches can land elsewhere.
List<int> searchSortedLeft(List<double> arr, List<double> keys) {
  final n = arr.length;
  return [
    for (final key in keys)
      () {
        if (n <= 0) return 0;
        var length = n;
        var half = length >> 1;
        length -= half;
        var base = arr[half] < key ? half : 0;
        while (length > 1) {
          half = length >> 1;
          length -= half;
          if (arr[base + half] < key) base += half;
        }
        return arr[base] < key ? base + 1 : base;
      }(),
  ];
}

/// numpy argmax: the first of equal largest values.
int argmax(List<double> v) {
  var best = 0;
  for (var i = 1; i < v.length; i++) {
    if (v[i] > v[best]) best = i;
  }
  return best;
}

// ================================================================ float32, as voices.py and intros.py
// Voice prints are float32 in numpy: every sum and product is rounded to float32 after each step,
// and the order of the steps changes the last bit. Checked bit for bit against numpy 2.5 / OpenBLAS
// 0.3.34 (Haswell kernels, chosen on CPUs without AVX-512) by test/naming_test.dart:
//   sum32            numpy pairwise summation of a float32 vector
//   sdot             float32 x @ y and x.dot(x): 4 x 8 FMA lanes, folded
//   sgemv            float32 matrix @ vector: OpenBLAS sgemv_t, 4 rows at a time, 8 FMA lanes per row
//   unit32/unitDot32 voices._unit (norm by pairwise sum) and intros._unit (norm by sdot)
//   npRound32        np.round on float32 (x * 10^n, rint, / 10^n, each in float32)
//   pyRound          Python's round(x, n)
//   linearSumAssignment  scipy's shortest augmenting path (Crouse), tie rules included
//   halfToDouble/doubleToHalf  numpy float16 (voiceprints.npz)

final Float32List _one = Float32List(1);

/// Round to the nearest float32, as numpy does after every float32 operation.
double f32(double x) {
  _one[0] = x;
  return _one[0];
}

final ByteData _bd = ByteData(8);
int _bits(double x) {
  _bd.setFloat64(0, x);
  return _bd.getInt64(0);
}

double _fromBits(int b) {
  _bd.setInt64(0, b);
  return _bd.getFloat64(0);
}

/// Exact sum: s + e == a + b.
(double, double) _twoSum(double a, double b) {
  final s = a + b;
  final bb = s - a;
  return (s, (a - (s - bb)) + (b - bb));
}

/// Round to odd: s is the nearest double to the true value s + e; returns the neighbour with an odd
/// last bit when the value is not exact. Rounding that again to fewer bits is then correct.
double _odd(double s, double e) {
  if (e == 0 || !s.isFinite) return s;
  final b = _bits(s);
  if (b & 1 == 1) return s;
  return _fromBits((e > 0) == (s > 0) ? b + 1 : b - 1);
}

/// a * b + c rounded once to float32 (the FMA instruction OpenBLAS uses), for float32 inputs.
double fma32(double a, double b, double c) {
  final (s, e) = _twoSum(a * b, c); // a * b is exact for float32 inputs
  return f32(_odd(s, e));
}

/// OpenBLAS sdot (Haswell): float32 x @ y of n numbers from offsets xo and yo.
double sdot(List<double> x, int xo, List<double> y, int yo, int n) {
  final n1 = n & -32;
  var dot = 0.0;
  if (n1 > 0) {
    final acc = Float64List(32);
    for (var i = 0; i < n1; i += 32) {
      for (var j = 0; j < 32; j++) {
        acc[j] = fma32(x[xo + i + j], y[yo + i + j], acc[j]);
      }
    }
    final a = Float64List(16); // each 8-lane accumulator folded to 4 lanes
    for (var k = 0; k < 4; k++) {
      for (var l = 0; l < 4; l++) {
        a[k * 4 + l] = f32(acc[k * 8 + l] + acc[k * 8 + l + 4]);
      }
    }
    final s = [for (var l = 0; l < 4; l++) f32(f32(a[l] + a[4 + l]) + f32(a[8 + l] + a[12 + l]))];
    dot = f32(f32(s[0] + s[1]) + f32(s[2] + s[3]));
  }
  for (var i = n1; i < n; i++) {
    dot += f32(x[xo + i] * y[yo + i]); // the C tail adds in double
  }
  return f32(dot);
}

/// OpenBLAS sgemv_t (Haswell): float32 matrix (rows x dim, row after row) @ vector, as numpy's
/// `matrix @ x`. One row is done as a dot product.
List<double> sgemv(List<double> m, int rows, int dim, List<double> x) {
  if (rows == 1) return [sdot(m, 0, x, 0, dim)];
  final out = <double>[];
  final n4 = rows ~/ 4 * 4;
  for (var r = 0; r < n4; r++) {
    out.add(_gemv4x4(m, r * dim, dim, x));
  }
  var r = n4;
  if ((rows - n4) & 2 != 0) {
    out
      ..add(_gemv4x2(m, r * dim, dim, x))
      ..add(_gemv4x2(m, (r + 1) * dim, dim, x));
    r += 2;
  }
  if ((rows - n4) & 1 != 0) out.add(_gemv4x1(m, r * dim, dim, x));
  return out;
}

double _hadd2(List<double> a) => f32(f32(a[0] + a[1]) + f32(a[2] + a[3]));

double _gemv4x4(List<double> m, int o, int n, List<double> x) {
  final acc = Float64List(8);
  var i = 0;
  if (n & 4 != 0) {
    for (var l = 0; l < 4; l++) {
      acc[l] = fma32(m[o + l], x[l], acc[l]);
    }
    i = 4;
  }
  for (; i + 8 <= n; i += 8) {
    for (var l = 0; l < 8; l++) {
      acc[l] = fma32(m[o + i + l], x[i + l], acc[l]);
    }
  }
  return _hadd2([for (var l = 0; l < 4; l++) f32(acc[l] + acc[l + 4])]);
}

double _gemv4x2(List<double> m, int o, int n, List<double> x) {
  final acc = Float64List(4);
  for (var i = 0; i + 4 <= n; i += 4) {
    for (var l = 0; l < 4; l++) {
      acc[l] = f32(acc[l] + f32(m[o + i + l] * x[i + l]));
    }
  }
  return _hadd2(acc);
}

double _gemv4x1(List<double> m, int o, int n, List<double> x) {
  final a = Float64List(4), b = Float64List(4);
  var i = 0;
  if (n & 4 != 0) {
    for (var l = 0; l < 4; l++) {
      a[l] = f32(a[l] + f32(m[o + l] * x[l]));
    }
    i = 4;
  }
  for (; i + 8 <= n; i += 8) {
    for (var l = 0; l < 4; l++) {
      a[l] = f32(a[l] + f32(m[o + i + l] * x[i + l]));
      b[l] = f32(b[l] + f32(m[o + i + 4 + l] * x[i + 4 + l]));
    }
  }
  return _hadd2([for (var l = 0; l < 4; l++) f32(a[l] + b[l])]);
}

double _pw32(List<double> a, int lo, int n) {
  if (n < 8) {
    var res = 0.0;
    for (var i = 0; i < n; i++) {
      res = f32(res + a[lo + i]);
    }
    return res;
  }
  if (n <= 128) {
    final r = [for (var j = 0; j < 8; j++) a[lo + j]];
    var i = 8;
    for (; i < n - (n % 8); i += 8) {
      for (var j = 0; j < 8; j++) {
        r[j] = f32(r[j] + a[lo + i + j]);
      }
    }
    var res = f32(f32(f32(r[0] + r[1]) + f32(r[2] + r[3])) + f32(f32(r[4] + r[5]) + f32(r[6] + r[7])));
    for (; i < n; i++) {
      res = f32(res + a[lo + i]);
    }
    return res;
  }
  var n2 = n ~/ 2;
  n2 -= n2 % 8;
  return f32(_pw32(a, lo, n2) + _pw32(a, lo + n2, n - n2));
}

/// numpy float32 `a.sum()` (pairwise summation) of n numbers from offset lo.
double sum32(List<double> a, [int lo = 0, int? n]) => f32(0.0 + _pw32(a, lo, n ?? a.length - lo));

final double _tiny = f32(1e-9);

/// voices._unit for float32 rows: v / (np.linalg.norm(v, axis=-1, keepdims=True) + 1e-9). In place.
void unitRows32(List<double> m, int rows, int dim) {
  final sq = Float64List(dim);
  for (var r = 0; r < rows; r++) {
    final o = r * dim;
    for (var j = 0; j < dim; j++) {
      sq[j] = f32(m[o + j] * m[o + j]);
    }
    final d = f32(f32(math.sqrt(sum32(sq))) + _tiny);
    for (var j = 0; j < dim; j++) {
      m[o + j] = f32(m[o + j] / d);
    }
  }
}

/// voices._unit of one float32 vector (a copy).
Float32List unit32(List<double> v) {
  final out = Float32List.fromList(v);
  unitRows32(out, 1, v.length);
  return out;
}

/// intros._unit of a float32 vector: v / (np.linalg.norm(v) + 1e-9), where the norm is an sdot.
Float32List unitDot32(List<double> v) {
  final d = f32(f32(math.sqrt(sdot(v, 0, v, 0, v.length))) + _tiny);
  return Float32List.fromList([for (final x in v) f32(x / d)]);
}

/// intros._unit of a float64 vector.
Float64List unitDot64(List<double> v) {
  final d = math.sqrt(ddotHaswell(v, v)) + 1e-9;
  return Float64List.fromList([for (final x in v) x / d]);
}

/// np.rint: to the nearest whole number, halves to even, keeping the sign of zero.
double rint(double y) {
  if (!y.isFinite) return y;
  final fl = y.floorToDouble();
  final d = y - fl;
  double r;
  if (d < 0.5) {
    r = fl;
  } else if (d > 0.5) {
    r = fl + 1;
  } else {
    r = fl % 2 == 0 ? fl : fl + 1;
  }
  return r == 0 && (y < 0 || y.isNegative) ? -0.0 : r;
}

/// np.round(x, n) on a float32 value: x * 10^n, rint, / 10^n, each in float32.
double npRound32(double x, int n) {
  final f = f32(math.pow(10.0, n).toDouble());
  return f32(rint(f32(x * f)) / f);
}

/// Python's round(x, n) for a float: correctly rounded, halves to even.
double pyRound(double x, int n) {
  if (!x.isFinite) return x;
  if (x.abs() >= 1e21) return x;
  var s = x.toStringAsFixed(n);
  // An exact half is possible only when x * 2^(n+1) is an odd whole number.
  final scaled = x * math.pow(2.0, n + 1);
  if (scaled == scaled.truncateToDouble() && scaled.abs() < 9e15 && scaled.toInt().isOdd) {
    final k = x * math.pow(10.0, n); // exact: an odd multiple of 1/2
    var r = k.floorToDouble();
    if (r % 2 != 0) r += 1;
    final digits = r.abs().toInt().toString().padLeft(n + 1, '0');
    final sign = r < 0 || (r == 0 && x < 0) ? '-' : '';
    s = n == 0 ? '$sign$digits' : '$sign${digits.substring(0, digits.length - n)}.${digits.substring(digits.length - n)}';
  }
  final v = double.parse(s);
  return v == 0 && x < 0 ? -0.0 : v;
}

/// scipy.optimize.linear_sum_assignment(cost) (minimising): [(row, column)] with rows ascending.
List<(int, int)> linearSumAssignment(List<List<double>> costRows) {
  var nr = costRows.length;
  if (nr == 0) return [];
  var nc = costRows[0].length;
  if (nc == 0) return [];
  final transpose = nc < nr;
  final cost = Float64List(nr * nc);
  for (var i = 0; i < nr; i++) {
    for (var j = 0; j < nc; j++) {
      if (transpose) {
        cost[j * nr + i] = costRows[i][j];
      } else {
        cost[i * nc + j] = costRows[i][j];
      }
    }
  }
  if (transpose) {
    final t = nr;
    nr = nc;
    nc = t;
  }
  for (final c in cost) {
    if (c.isNaN || c == double.negativeInfinity) throw ArgumentError('matrix contains invalid numeric entries');
  }
  final u = Float64List(nr), v = Float64List(nc);
  final shortest = Float64List(nc);
  final path = List<int>.filled(nc, -1);
  final col4row = List<int>.filled(nr, -1);
  final row4col = List<int>.filled(nc, -1);
  final sr = List<bool>.filled(nr, false), sc = List<bool>.filled(nc, false);
  final remaining = List<int>.filled(nc, 0);
  for (var curRow = 0; curRow < nr; curRow++) {
    // shortest augmenting path from curRow
    var minVal = 0.0;
    var i = curRow;
    var numRemaining = nc;
    for (var it = 0; it < nc; it++) {
      remaining[it] = nc - it - 1;
    }
    sr.fillRange(0, nr, false);
    sc.fillRange(0, nc, false);
    shortest.fillRange(0, nc, double.infinity);
    var sink = -1;
    while (sink == -1) {
      var index = -1;
      var lowest = double.infinity;
      sr[i] = true;
      for (var it = 0; it < numRemaining; it++) {
        final j = remaining[it];
        final r = minVal + cost[i * nc + j] - u[i] - v[j];
        if (r < shortest[j]) {
          path[j] = i;
          shortest[j] = r;
        }
        if (shortest[j] < lowest || (shortest[j] == lowest && row4col[j] == -1)) {
          lowest = shortest[j];
          index = it;
        }
      }
      minVal = lowest;
      if (minVal == double.infinity) throw ArgumentError('cost matrix is infeasible');
      final j = remaining[index];
      if (row4col[j] == -1) {
        sink = j;
      } else {
        i = row4col[j];
      }
      sc[j] = true;
      remaining[index] = remaining[--numRemaining];
    }
    u[curRow] += minVal;
    for (var k = 0; k < nr; k++) {
      if (sr[k] && k != curRow) u[k] += minVal - shortest[col4row[k]];
    }
    for (var j = 0; j < nc; j++) {
      if (sc[j]) v[j] -= minVal - shortest[j];
    }
    var j = sink;
    while (true) {
      final k = path[j];
      row4col[j] = k;
      final t = col4row[k];
      col4row[k] = j;
      j = t;
      if (k == curRow) break;
    }
  }
  if (transpose) {
    final order = List<int>.generate(nr, (k) => k)..sort((a, b) => col4row[a].compareTo(col4row[b]));
    return [for (final k in order) (col4row[k], k)];
  }
  return [for (var k = 0; k < nr; k++) (k, col4row[k])];
}

// ---------------------------------------------------------------- float16 (voiceprints.npz)

/// IEEE half (as stored by numpy float16) to a double.
double halfToDouble(int h) {
  final s = (h >> 15) & 1, e = (h >> 10) & 0x1f, m = h & 0x3ff;
  double v;
  if (e == 0) {
    v = m * math.pow(2.0, -24).toDouble();
  } else if (e == 31) {
    v = m == 0 ? double.infinity : double.nan;
  } else {
    v = (1024 + m) * math.pow(2.0, e - 25).toDouble();
  }
  return s == 1 ? -v : v;
}

/// A double to the nearest half (halves to even), as numpy's astype(np.float16).
int doubleToHalf(double x) {
  final b = _bits(x);
  final sign = (b >> 48) & 0x8000;
  final exp = (b >> 52) & 0x7ff;
  var mant = b & 0xfffffffffffff;
  if (exp == 0x7ff) return sign | 0x7c00 | (mant != 0 ? 0x200 : 0);
  final e = exp - 1023; // value = 1.mant * 2^e
  if (e > 15) return sign | 0x7c00;
  if (exp == 0 && mant == 0) return sign;
  // the half's least significant bit is worth 2^-24 for subnormals, 2^(e-10) otherwise
  final lsbExp = e < -14 ? -24 : e - 10;
  // value / 2^lsbExp, as an integer part and the bits below it
  mant |= exp == 0 ? 0 : (1 << 52);
  final shift = 52 - (e - lsbExp); // bits of mant below the half's lsb
  if (exp == 0 || shift > 63) return sign; // far below the smallest half
  final q = mant >> shift;
  final rest = mant - (q << shift);
  final half = 1 << (shift - 1);
  var r = q;
  if (rest > half || (rest == half && q.isOdd)) r += 1;
  // r counts lsb units: subnormal (lsbExp -24) or 1.xxx with the hidden bit
  if (lsbExp == -24) return sign | r; // r may reach 0x400 = smallest normal, which is the same bits
  final hexp = e + 15;
  return sign | ((hexp << 10) + (r - 1024)); // carrying into the exponent works on the bits
}
