// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {LarkspurCrowdSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) private balances;

    constructor(uint256 supply) {
        balances[msg.sender] = supply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "insufficient token balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract LarkspurCrowdSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Contributed(address indexed buyer, uint256 amountPaid, uint256 tokensBought, uint256 newContribution);
    event PerAccountCapUpdated(uint256 newCap);
    event ProceedsWithdrawn(address indexed to, uint256 amount);

    function _deploy(uint256 accountCap_, uint256 saleCap_) internal returns (MockToken token, LarkspurCrowdSale sale) {
        token = new MockToken(1000 ether);
        sale = new LarkspurCrowdSale(IERC20(address(token)), 1 ether, accountCap_, saleCap_);
        require(token.transfer(address(sale), 500 ether), "token funding failed");
    }

    function testConstructorStoresConfiguration() external {
        MockToken token = new MockToken(1000 ether);
        LarkspurCrowdSale sale = new LarkspurCrowdSale(IERC20(address(token)), 2 ether, 3 ether, 10 ether);
        require(sale.admin() == address(this), "wrong admin");
        require(sale.saleToken() == address(token), "wrong token");
        require(sale.pricePerToken() == 2 ether, "wrong price");
        require(sale.perAccountCap() == 3 ether, "wrong account cap");
        require(sale.saleCap() == 10 ether, "wrong sale cap");
        require(sale.totalRaised() == 0, "nonzero raised");
        require(sale.contributions(address(this)) == 0, "nonzero contribution");
    }

    function testContributeTransfersTokensAndEmits() external {
        (MockToken token, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);
        address buyer = address(0xB0B);
        vm.deal(buyer, 5 ether);

        vm.expectEmit(true, false, false, true, address(sale));
        emit Contributed(buyer, 1 ether, 1 ether, 1 ether);
        vm.prank(buyer);
        sale.contribute{value: 1 ether}();

        require(sale.contributions(buyer) == 1 ether, "contribution not recorded");
        require(sale.totalRaised() == 1 ether, "raised not updated");
        require(token.balanceOf(buyer) == 1 ether, "tokens not delivered");
        require(token.balanceOf(address(sale)) == 499 ether, "sale token balance wrong");
    }

    function testMultipleActorsAccumulateContributions() external {
        (MockToken token, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);
        address buyerOne = address(0xB0B1);
        address buyerTwo = address(0xB0B2);
        vm.deal(buyerOne, 5 ether);
        vm.deal(buyerTwo, 5 ether);

        vm.prank(buyerOne);
        sale.contribute{value: 1 ether}();
        vm.prank(buyerTwo);
        sale.contribute{value: 0.5 ether}();

        require(sale.contributions(buyerOne) == 1 ether, "buyer one contribution wrong");
        require(sale.contributions(buyerTwo) == 0.5 ether, "buyer two contribution wrong");
        require(sale.totalRaised() == 1.5 ether, "total raised wrong");
        require(token.balanceOf(buyerOne) == 1 ether, "buyer one tokens wrong");
        require(token.balanceOf(buyerTwo) == 0.5 ether, "buyer two tokens wrong");
    }

    function testAdminUpdatesPerAccountCapAndEmits() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);

        vm.expectEmit(false, false, false, true, address(sale));
        emit PerAccountCapUpdated(4 ether);
        sale.setPerAccountCap(4 ether);

        require(sale.perAccountCap() == 4 ether, "cap not updated");
    }

    function testAdminWithdrawsProceedsAndEmits() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);
        vm.deal(address(this), 5 ether);
        sale.contribute{value: 2 ether}();
        address payee = address(0x9A1);

        vm.expectEmit(true, false, false, true, address(sale));
        emit ProceedsWithdrawn(payee, 1 ether);
        sale.withdrawProceeds(payable(payee), 1 ether);

        require(payee.balance == 1 ether, "payee did not receive proceeds");
        require(address(sale).balance == 1 ether, "sale balance wrong");
    }

    function testContributionAboveAccountCapReverts() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);
        vm.deal(address(this), 5 ether);
        sale.contribute{value: 1.5 ether}();

        try sale.contribute{value: 1 ether}() {
            revert("expected AccountCapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AccountCapExceeded.selector)), "wrong error");
        }

        require(sale.contributions(address(this)) == 1.5 ether, "contribution changed after revert");
        require(sale.totalRaised() == 1.5 ether, "raised changed after revert");
    }

    function testContributionAboveSaleCapReverts() external {
        (, LarkspurCrowdSale sale) = _deploy(10 ether, 2 ether);
        vm.deal(address(this), 5 ether);
        sale.contribute{value: 2 ether}();

        try sale.contribute{value: 1}() {
            revert("expected SaleCapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SaleCapExceeded.selector)), "wrong error");
        }

        require(sale.totalRaised() == 2 ether, "raised changed after revert");
    }

    function testZeroValueContributionReverts() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);

        try sale.contribute{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testZeroAmountWithdrawalReverts() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);
        vm.deal(address(this), 5 ether);
        sale.contribute{value: 1 ether}();

        try sale.withdrawProceeds(payable(address(0x9A1)), 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testWithdrawalAboveBalanceReverts() external {
        (, LarkspurCrowdSale sale) = _deploy(2 ether, 10 ether);

        try sale.withdrawProceeds(payable(address(0x9A1)), 1 ether) {
            revert("expected InsufficientProceeds");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientProceeds.selector)), "wrong error");
        }
    }
}
