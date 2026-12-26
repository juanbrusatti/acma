require 'test_helper'
require 'roo'

# Covers the stage 5 stock-screen consistency change to ScrapsController#export:
# the exported file must only include scraps that physically exist in stock
# (Scrap.existing), never ones a still-pending optimization would only
# create once confirmed.
class ScrapsControllerTest < ActionDispatch::IntegrationTest
  def build_scrap(attrs = {})
    Scrap.create!({
      ref_number: rand(1..100_000),
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100
    }.merge(attrs))
  end

  test "export excludes scraps pending creation by an unconfirmed optimization" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap(ref_number: 111_111)
    reserved = build_scrap(ref_number: 222_222, optimization_dst_id: optimization.id)
    pending_creation = Scrap.create!(
      input_work: "OBRA TEST", scrap_type: "LAM", thickness: "5+5", color: "STB",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    get export_scraps_url(format: :xlsx)
    assert_response :success

    temp_file = Tempfile.new(['export_test', '.xlsx'])
    temp_file.binmode
    temp_file.write(response.body)
    temp_file.rewind

    spreadsheet = Roo::Spreadsheet.open(temp_file.path)
    sheet = spreadsheet.sheet(0)
    ref_numbers = (2..sheet.last_row).map { |row| sheet.row(row)[0] }

    # Exactly Scrap.existing's rows are exported - this is what actually
    # proves the pending-creation scrap was excluded (its own ref_number is
    # nil, same as some unrelated fixture rows with a non-numeric
    # ref_number, so comparing by value alone wouldn't be reliable).
    assert_equal Scrap.existing.count, ref_numbers.size
    assert_includes ref_numbers, available.ref_number
    assert_includes ref_numbers, reserved.ref_number
  ensure
    temp_file&.close
    temp_file&.unlink
  end
end
