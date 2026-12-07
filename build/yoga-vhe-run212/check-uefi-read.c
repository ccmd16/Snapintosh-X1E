/* Reuse the synthetic image profile and compare larger buffers against firmware request limits. */
#define main check_existing_profiles
#include "../yoga-vhe-run203/check-image-read-size.c"
#undef main

int main(void)
{
    if (check_existing_profiles()) return 1;
    check(16, 8, 25);
    check(16, 16, 13);
    return 0;
}
