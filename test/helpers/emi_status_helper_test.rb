require "test_helper"

class EmiStatusHelperTest < ActionView::TestCase
  include ApplicationHelper

  test "an installment whose date has arrived shows as Paid with its full amount" do
    emi = ShgLoanEmi.new(due_date: Date.current - 5, due_amount: 1_035, paid_amount: 0)

    assert_equal "Paid", display_emi_status(emi)
    assert_equal 1_035, emi.collected_amount
    assert_equal 0, emi.pending_amount
  end

  test "an installment still to come shows its recorded payment" do
    emi = ShgLoanEmi.new(due_date: Date.current + 5, due_amount: 1_035, paid_amount: 200)

    assert_equal "Pending", display_emi_status(emi)
    assert_equal 200, emi.collected_amount
    assert_equal 835, emi.pending_amount
  end
end
