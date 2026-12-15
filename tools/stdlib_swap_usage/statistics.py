import statistics as st
from fractions import Fraction
from decimal import Decimal
d = [2.5, 3.1, 4.7, 5.0, 5.0, 7.2, 9.9]
print(st.mean(d), st.fmean(d), st.geometric_mean([1, 2, 4, 8]), st.harmonic_mean([40, 60]))
print(st.median(d), st.median_low([1, 3, 5, 7]), st.median_high([1, 3, 5, 7]), st.median_grouped([1, 2, 2, 3, 4]))
print(st.mode(d), st.multimode([1, 1, 2, 2, 3]))
print(st.pvariance(d), st.variance(d), st.pstdev(d), st.stdev(d))
print(st.variance([1, 2, 3, 4], 2.5), st.stdev([1, 2, 3, 4], 2.5))
print(st.quantiles(d, n=4), st.quantiles(d, n=5, method="inclusive"))
x, y = [1, 2, 3, 4, 5], [2, 4, 5, 4, 5]
print(st.covariance(x, y), st.correlation(x, y), st.linear_regression(x, y))
print(st.correlation(x, y, method="ranked"))
print(st.mean([Fraction(1, 3), Fraction(1, 6)]), st.mean([Decimal("1.5"), Decimal("2.5")]), st.mean([1, 2]))
print(st.mean(range(1, 10)), st.median(range(10)))
for f, a in ((st.mean, []), (st.mode, []), (st.stdev, [1]), (st.geometric_mean, [-1]), (st.harmonic_mean, [0, 1])):
    try:
        f(a)
    except st.StatisticsError as e:
        print("StatisticsError", e)
nd = st.NormalDist(10, 2)
print(nd.mean, nd.stdev, nd.variance, round(nd.pdf(11), 6), round(nd.cdf(12), 6), round(nd.inv_cdf(0.9), 6))
print(nd + 1, nd * 2, round(nd.overlap(st.NormalDist(11, 2)), 6), round(nd.zscore(14), 3))
print(st.NormalDist.from_samples(d), nd.quantiles(4))
print(st.fmean([1, 2, 3], weights=[3, 2, 1]), st.kde([1, 2, 3], 1.0)(2.0) > 0)
