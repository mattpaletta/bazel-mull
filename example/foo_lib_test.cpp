#include "example/foo_lib.h"

#include <gtest/gtest.h>

TEST(InRange, IncludesTheBounds) {
  EXPECT_TRUE(foo::in_range(0, 0, 10));
  EXPECT_TRUE(foo::in_range(10, 0, 10));
  EXPECT_FALSE(foo::in_range(-1, 0, 10));
  EXPECT_FALSE(foo::in_range(11, 0, 10));
}

TEST(Sum, AddsTheValues) {
  EXPECT_EQ(foo::sum({1, 2, 3, 4}), 10);
  EXPECT_EQ(foo::sum({}), 0);
}
