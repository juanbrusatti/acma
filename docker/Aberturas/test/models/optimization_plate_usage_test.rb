require 'test_helper'

class OptimizationPlateUsageTest < ActiveSupport::TestCase
  def build_usage(quantity)
    optimization = Optimization.create!(status: "pendiente")
    glassplate = Glassplate.create!(
      glass_type: "LAM", thickness: "3+3", color: "INC", width: 100, height: 100, quantity: 10
    )
    OptimizationPlateUsage.new(optimization: optimization, glassplate: glassplate, quantity: quantity)
  end

  test "quantity must be greater than 0" do
    usage = build_usage(0)
    assert_not usage.valid?
    assert_includes usage.errors[:quantity], "debe ser mayor que 0"
  end

  test "rejects negative quantity" do
    usage = build_usage(-1)
    assert_not usage.valid?
    assert_includes usage.errors[:quantity], "debe ser mayor que 0"
  end

  test "accepts a positive quantity" do
    usage = build_usage(1)
    assert usage.valid?, usage.errors.full_messages.join(", ")
  end

  test "requires quantity to be present" do
    usage = build_usage(nil)
    assert_not usage.valid?
    assert_includes usage.errors[:quantity], "no puede estar en blanco"
  end
end
