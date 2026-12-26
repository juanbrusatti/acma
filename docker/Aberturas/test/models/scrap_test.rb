require 'test_helper'

class ScrapTest < ActiveSupport::TestCase
  test "requires all mandatory attributes" do
    scrap = Scrap.new
    assert_not scrap.valid?
    assert_includes scrap.errors[:ref_number], "El número de referencia no puede estar en blanco"
    assert_includes scrap.errors[:scrap_type], "El tipo de vidrio no puede estar en blanco"
    assert_includes scrap.errors[:thickness], "El grosor del retazo no puede estar en blanco"
    assert_includes scrap.errors[:color], "El color no puede estar en blanco"
    assert_includes scrap.errors[:width], "El ancho del retazo no puede estar en blanco"
    assert_includes scrap.errors[:height], "El alto del retazo no puede estar en blanco"
  end

  test "validates enum values" do
    scrap = Scrap.new(
      ref_number: "TEST001",
      input_work: "OBRA TEST 1",
      scrap_type: "INVALID",
      thickness: "3+3",
      color: "INC",
      width: 100,
      height: 100,
    )

    assert_not scrap.valid?
    assert_includes scrap.errors[:scrap_type], "El tipo debe ser uno de: LAM, FLO, COL"
  end

  test "creates a valid record with all required attributes" do
    scrap = Scrap.new(
      ref_number: "TEST001",
      input_work: "OBRA TEST 1",
      scrap_type: "LAM",
      thickness: "3+3",
      color: "INC",
      width: 100,
      height: 100,
    )

    assert scrap.valid?, scrap.errors.full_messages.join(", ")
  end

  # --- Optimization reservation scopes ---

  def build_scrap(attrs = {})
    Scrap.create!({
      ref_number: 1,
      input_work: "OBRA TEST 1",
      scrap_type: "LAM",
      thickness: "3+3",
      color: "INC",
      width: 100,
      height: 100
    }.merge(attrs))
  end

  test "available scope only includes scraps with no optimization reference" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap(ref_number: 1)
    reserved = build_scrap(ref_number: 2, optimization_dst_id: optimization.id)
    pending_creation = Scrap.create!(
      input_work: "OBRA TEST 1", scrap_type: "LAM", thickness: "3+3", color: "INC",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    assert_includes Scrap.available, available
    assert_not_includes Scrap.available, reserved
    assert_not_includes Scrap.available, pending_creation
  end

  test "reserved scope includes any scrap with optimization_dst_id present" do
    optimization = Optimization.create!(status: "pendiente")

    reserved = build_scrap(ref_number: 1, optimization_dst_id: optimization.id)
    available = build_scrap(ref_number: 2)

    assert_includes Scrap.reserved, reserved
    assert_not_includes Scrap.reserved, available
  end

  test "pending_creation scope includes any scrap with optimization_src_id present" do
    optimization = Optimization.create!(status: "pendiente")

    pending_creation = Scrap.create!(
      input_work: "OBRA TEST 1", scrap_type: "LAM", thickness: "3+3", color: "INC",
      width: 100, height: 100, optimization_src_id: optimization.id
    )
    available = build_scrap(ref_number: 2)

    assert_includes Scrap.pending_creation, pending_creation
    assert_not_includes Scrap.pending_creation, available
  end

  test "existing scope excludes only scraps pending creation by an unconfirmed optimization" do
    optimization = Optimization.create!(status: "pendiente")

    available = build_scrap(ref_number: 1)
    reserved = build_scrap(ref_number: 2, optimization_dst_id: optimization.id)
    pending_creation = Scrap.create!(
      input_work: "OBRA TEST 1", scrap_type: "LAM", thickness: "3+3", color: "INC",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    assert_includes Scrap.existing, available
    assert_includes Scrap.existing, reserved
    assert_not_includes Scrap.existing, pending_creation
  end

  # --- Reserved scrap edit/destroy protection ---

  test "a reserved scrap cannot be destroyed" do
    optimization = Optimization.create!(status: "pendiente")
    scrap = build_scrap(optimization_dst_id: optimization.id)

    assert_not scrap.destroy
    assert_includes scrap.errors[:base], "No se puede eliminar un retazo reservado por una optimización pendiente"
    assert Scrap.exists?(scrap.id)
  end

  test "a reserved scrap cannot have its dimensions edited" do
    optimization = Optimization.create!(status: "pendiente")
    scrap = build_scrap(optimization_dst_id: optimization.id)

    scrap.width = 999
    assert_not scrap.valid?(:update)
    assert_includes scrap.errors[:base], "No se puede modificar un retazo reservado por una optimización pendiente"
  end

  test "a reserved scrap can have its optimization_* columns cleared" do
    optimization = Optimization.create!(status: "pendiente")
    scrap = build_scrap(optimization_dst_id: optimization.id)

    scrap.optimization_dst_id = nil
    assert scrap.valid?(:update)
    assert scrap.save
  end

  # --- ref_number presence ---

  test "ref_number is required unless optimization_src_id is present" do
    scrap = Scrap.new(
      input_work: "OBRA TEST 1", scrap_type: "LAM", thickness: "3+3", color: "INC",
      width: 100, height: 100
    )

    assert_not scrap.valid?
    assert_includes scrap.errors[:ref_number], "El número de referencia no puede estar en blanco"
  end

  test "ref_number is not required when optimization_src_id is present" do
    optimization = Optimization.create!(status: "pendiente")
    scrap = Scrap.new(
      input_work: "OBRA TEST 1", scrap_type: "LAM", thickness: "3+3", color: "INC",
      width: 100, height: 100, optimization_src_id: optimization.id
    )

    assert scrap.valid?, scrap.errors.full_messages.join(", ")
  end
end
