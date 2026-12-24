import 'position.dart';
import 'traffic.dart';

/// Whether a place lies in Germany, give or take a kilometre. The timetable on the phone has every
/// trip there, and of what runs abroad only the trains that cross the border.
bool isInGermany(double lat, double lon) {
  if (lat < _south || lat > _north || lon < _west || lon > _east) return false;
  var inside = false;
  var (ay, ax) = _border.last;
  for (final (by, bx) in _border) {
    if ((ay > lat) != (by > lat) && lon < (bx - ax) * (lat - ay) / (by - ay) + ax) inside = !inside;
    (ay, ax) = (by, bx);
  }
  return inside;
}

const _south = 47.2, _north = 55.3, _west = 5.7, _east = 15.2;

/// Made from Natural Earth, which is in the public domain. On the coast it runs some way out in the sea.
final List<Point> _border = readPolyline(
  r'u_bBkvJgE~AQ_AqAYUyAoABk@jBoAFHnFqDr@a@mAh@iBsAuAeCmHYXVz@S|@gBN_F{Dq@wAuESyATmDrEg@Ju@W_@lBg@t@aAKe@xCk@?u@m@'
  r's@bAi@EiAmFCuCw@bAg@yAbAeEEsAf@o@RmBXMEi@o@NSQViDw@_Ci@iECqDsBiDm@t@eAnE{@HqBcDUaD{AgBWyAmBqDaBTyCeAuCbC`@nC{@'
  r'vJg@r@sCn@a@kB_@h@uADo@uAOeG\iH{Ae@aHe@}EiEwBy@sGh@cBo@{A?k@vEgAZo@jFs@bBgE`AAfPuA~A}B~@{BLwBa@aBiAq@mAeAcIgA{'
  r'As@aDWoJ{@aEI}I_A_GCeHo@wEQwKv@gErAmB[sCPiCnA{CdC}AcKmFmBmDg@oFeAOi@VWbCgAjCiCbCyEv@oDo@eBl@^hDe@xCiDvEiCdAoIb'
  r'@yF[kBg@aJgFqBeD[_Cl@uDz@n@|AR~Aa@o@uBcBSBaAdBu@xAMH{@n@BvCcAvAPHmBa@wDNaD~AgQ~A_BAeD_@qBVgAeA{@iAeC?m@}AmAMcA'
  r'R}@`@Sb@r@x@[?oBp@mAg@Lk@lAk@_@HsAoB^S[Ji@jAe@Zy@WcDRaBz@iBKgCtHgFvDYrAkDV_H|@kCpAyHvAgDgBgFcEaCyBoEW{E|@aGbBi'
  r'DxDkDpAu@xB[zC`@vBfBr@vBCxDxDN|@eBaB}E{AmBq@{CoBqESiDNaDsAeOaAyAsAuFgIwHcB{DE{C`AkCPqQuC}@eB{Ao@wAW{BkByDy@mID'
  r'sC`AiDxBkBPkDj@gBjAmB~AcAhDk@rBLp@qA~AiAxBc@zBLdBuApA{FbG}K|@iAjB{@bD?G~D]fBl@^fC}DHm@UMY}BvAw@nG]}@xDi@ZGTj@E'
  r'b@nA|@BrBeAjDKdCoBdIuAdAmA~BxBpBQnD`BlDbKvBe@n@Jl@x@d@}C~CoIhBeBbAoB\wB~BeEtB~@~@g@bBtAp@|Az@GnCwAb@D~@oEj@g@z'
  r'@C^`@b@WlBf@|AsClDzBdDZnCxDp@L`A}AfB[xBiDrBYvA`An@DrBgKl@mAd@W`@N`DYzBsBlAGhB|@|FhAdH~DjA~A|A`@l@p@C`D}@tDiAJi'
  r'Ai@\vBOb@eCi@{AfDZzDg@bAGzBjA~@NcBj@B`AiDdALf@bA@dF|@pAzAxH@tCh@fA?|@dAJj@hB`@jPRr@v@?hAt@bAjBG`Bq@z@l@vAv@f@L'
  r'p@YzAhCxA\x@B~GrB\`AbBAlAiAdETtChA~AJfJ`@|@v@Rh@tBtBdCnAv@bBKXh@]lAyAd@g@r@c@GWfBcATO`BpAOd@p@fBqD`AYfAL`AeBbA'
  r'[vBeIFkA^k@dADx@uBzAVxA~@?h@zAN~@`C~@{@~@}CjBUh@mA`Cw@h@aBzCe@jAgDpB}ARuCa@{@XqB`A{Bx@[dHiIp@oFrBwCtBq@|@qBF[{'
  r'@mAp@cEjB{@r@mDtE}DzAv@t@{@h@^fC?zA|@XrAfA`@YhB{@~Ac@hERxBbBUjAh@`BDtBdAlCjG^tGt@hEjBdEVjCzClFfAc@dBoCbBy@lAmC'
  r'bD{BzFvDBcFvAeBzAUpBdAlAThBIx@nAI~BiDjIiATaAq@s@tA[DQnDtA`FDzA{@pBaAf@VlJo@j@i@S^~@j@o@pACnAnAI`NV`Dn@bA]hK`@t'
  r'@pAd@`@j@NtGj@v@d@[d@XT~CrAnCG~@w@BETlAtEAxEo@|@i@KcA|Ae@lBi@N]w@KZ`@~D]p@aAhH~@zAEtBa@fAy@CB^l@UtAPnA{@p@@zAr'
  r'@|@rBbCdCp@jCL~Ca@^w@iAwB_@^nFmBfAk@s@aB~AFtAiBlAObGuA^DbAdBdBR~DW`CgFfPKtC[^Q`I`@bARzCi@tB[d@e@A[bAA`@p@H@tBk'
  r'Ap@q@_@Cx@{@z@n@PNn@sA~@?l@^CPf@PjCnAp@h@rAh@Ij@gBm@uEN{AjA@Fd@rA^Bh@}@fAZdBl@b@FbEYfBk@`@KbBJfB~AtDL~A?fGu@^K'
  r'nChAfBXjDo@dD_@AUkANzBs@AeClCkANy@s@aBVcBc@We@oADo@g@eAMy@cAm@BiBtAgCGeCgAoCoCuB_@y@}A}BX}DoAk@cAk@RsCU{AwAwBq'
  r'EkAYKaBw@g@_@cBwG_EWtDoBzHDrC_@bDVzAC~Dq@x@m@nD}AhBg@KInBUPNzAp@`@LjAn@v@SpFs@fCd@JZnAa@v@qBXq@fDGpCnAQl@r@OhE'
  r'm@~@_AI@l@kAb@Sn@c@@kBbDk@Pa@i@gA`Bm@LkAnENzBwFEiC_Cm@RsA{CgD]QzD}@zBDdAs@`@u@`CwBpAFf@aFhCiD}@WTk@Mc@sAiA\}@{'
  r'Ae@oCsAo@McDyAfAyBYwAt@UpF{@z@eAVqBcDQ|Cg@\YGqB~B',
  precision: 3,
);
