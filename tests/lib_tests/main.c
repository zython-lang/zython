#include <stdio.h>
#include "mathlib.h"
int main(void) {
    printf("%lld\n", (long long)add(2, 40));
    printf("%.3f\n", hyp(3.0, 4.0));
    printf("%s\n", greet("zython"));
    printf("%lld %lld\n", (long long)calls(), (long long)fib(50));
    return 0;
}
