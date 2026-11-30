require "test_helper"

class EmiStatusHelperTest < ActionView::TestCase
  include ApplicationHelper

  test "an unpaid installment past its due date shows as Overdue, not Paid" do
    emi = ShgLoanEmi.new(due_date: Date.current - 5, due_amount: 1_035, paid_amount: 0)

    assert_equal "Overdue", display_emi_status(emi)
    assert_equal "overdue", display_emi_status_class(emi)
  end

  test "paid and upcoming installments" do
    assert_equal "Paid", display_emi_status(ShgLoanEmi.new(due_date: Date.current - 5, due_amount: 1_035, paid_amount: 1_035))
    assert_equal "Pending", display_emi_status(ShgLoanEmi.new(due_date: Date.current + 5, due_amount: 1_035, paid_amount: 0))
    assert_equal "Overdue", display_emi_status(ShgLoanEmi.new(due_date: Date.current - 5, due_amount: 1_035, paid_amount: 500))
  end
end
