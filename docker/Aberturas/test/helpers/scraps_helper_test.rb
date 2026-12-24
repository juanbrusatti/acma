require 'test_helper'

class ScrapsHelperTest < ActionView::TestCase
  include ScrapsHelper

  # Deliberately uses a color/type/thickness combo not present in
  # test/fixtures/scraps.yml, so these lookups never mix with unrelated
  # fixture rows.
  def build_scrap(attrs = {})
    Scrap.create!({
      input_work: "OBRA TEST", scrap_type: "COL", thickness: "5mm", color: "NTR",
      width: 100, height: 100
    }.merge(attrs))
  end

  test "returns 1 when no scrap of that combo exists" do
    assert_equal 1, define_number_ref("COL", "5mm", "NTR")
  end

  test "returns max existing ref_number plus one" do
    build_scrap(ref_number: 3)
    build_scrap(ref_number: 7)

    assert_equal 8, define_number_ref("COL", "5mm", "NTR")
  end

  test "ignores scraps pending creation (nil ref_number) even when they sort first" do
    # On PostgreSQL, ORDER BY ref_number DESC sorts NULLs first, so a scrap
    # still pending creation (no ref_number yet) must never be picked as the
    # "last" scrap - otherwise last_scrap.ref_number + 1 blows up on nil.
    build_scrap(ref_number: nil, optimization_src_id: Optimization.create!(status: "pendiente").id)
    build_scrap(ref_number: 4)

    assert_equal 5, define_number_ref("COL", "5mm", "NTR")
  end

  test "different scrap_type/thickness/color combos do not interfere" do
    build_scrap(ref_number: 9, scrap_type: "LAM", thickness: "5+5", color: "STB")

    assert_equal 1, define_number_ref("COL", "5mm", "NTR")
  end
end
