require 'test_helper'

# Only covers ScrapImporter#generate_ref_number (a private method reached via
# the public #import for rows with no REFERENCIA column). Building a real
# .xlsx fixture to exercise the whole import flow is out of scope here; the
# bug being covered is specifically in how this lookup orders scraps by
# ref_number, which is independent of file parsing.
class ScrapImporterTest < ActiveSupport::TestCase
  # Deliberately uses a color/type/thickness combo not present in
  # test/fixtures/scraps.yml, so this lookup never mixes with unrelated
  # fixture rows.
  def build_scrap(attrs = {})
    Scrap.create!({
      input_work: "OBRA TEST", scrap_type: "COL", thickness: "5mm", color: "NTR",
      width: 100, height: 100
    }.merge(attrs))
  end

  def importer
    # #generate_ref_number never touches @file_path, so a nonexistent path
    # is fine - we're only exercising the private lookup method.
    ScrapImporter.new("nonexistent.xlsx")
  end

  test "generate_ref_number returns 1 when no scrap of that combo exists" do
    assert_equal 1, importer.send(:generate_ref_number, "COL", "5mm", "NTR")
  end

  test "generate_ref_number returns max existing ref_number plus one" do
    build_scrap(ref_number: 3)
    build_scrap(ref_number: 7)

    assert_equal 8, importer.send(:generate_ref_number, "COL", "5mm", "NTR")
  end

  test "generate_ref_number ignores scraps pending creation (nil ref_number) even when they sort first" do
    # On PostgreSQL, ORDER BY ref_number DESC sorts NULLs first, so a scrap
    # still pending creation (no ref_number yet) must never be picked as the
    # "last" scrap - otherwise last_scrap.ref_number + 1 blows up on nil.
    build_scrap(ref_number: nil, optimization_src_id: Optimization.create!(status: "pendiente").id)
    build_scrap(ref_number: 4)

    assert_equal 5, importer.send(:generate_ref_number, "COL", "5mm", "NTR")
  end
end
