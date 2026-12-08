// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {PinecrestFixedSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockSaleToken is IERC20 {
    mapping(address => uint256) private balances;
    bool private failTransfers;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function setFailTransfers(bool value) external {
        failTransfers = value;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (failTransfers) {
            return false;
        }
        uint256 fromBalance = balances[msg.sender];
        require(fromBalance >= amount, "insufficient");
        balances[msg.sender] = fromBalance - amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }
}

contract PinecrestFixedSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Purchase(address indexed buyer, address indexed recipient, uint256 tokenAmount, uint256 cost);
    event ProceedsWithdrawn(address indexed treasury, uint256 amount);

    function testBuyBatchTransfersTokensUpdatesSoldAndEmits() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 2 wei, 100);
        token.mint(address(sale), 100);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0xA1);
        recipients[1] = address(0xB2);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 3;
        amounts[1] = 4;

        vm.deal(address(this), 14 wei);

        vm.expectEmit(true, true, false, true, address(sale));
        emit Purchase(address(this), address(0xA1), 3, 6);
        vm.expectEmit(true, true, false, true, address(sale));
        emit Purchase(address(this), address(0xB2), 4, 8);
        sale.buyBatch{value: 14 wei}(recipients, amounts);

        require(token.balanceOf(address(0xA1)) == 3, "recipient one balance");
        require(token.balanceOf(address(0xB2)) == 4, "recipient two balance");
        require(sale.soldTokens() == 7, "sold");
        require(sale.remainingTokens() == 93, "remaining");
        require(address(sale).balance == 14 wei, "eth held");
    }

    function testQuoteBatchReturnsExactCost() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 5 wei, 1000);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 2;
        amounts[1] = 7;
        amounts[2] = 1;

        require(sale.quoteBatch(amounts) == 50, "quote");
        require(sale.pricePerToken() == 5, "price");
        require(sale.saleCap() == 1000, "cap");
    }

    function testMultipleBuyersAccumulateCumulativeSold() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 20);
        token.mint(address(sale), 20);

        address buyer = address(0xBEEF);
        address[] memory firstRecipients = new address[](1);
        firstRecipients[0] = address(this);
        uint256[] memory firstAmounts = new uint256[](1);
        firstAmounts[0] = 6;
        vm.deal(address(this), 6 wei);
        sale.buyBatch{value: 6 wei}(firstRecipients, firstAmounts);

        address[] memory secondRecipients = new address[](2);
        secondRecipients[0] = buyer;
        secondRecipients[1] = address(0xCAFE);
        uint256[] memory secondAmounts = new uint256[](2);
        secondAmounts[0] = 5;
        secondAmounts[1] = 4;
        vm.deal(buyer, 9 wei);
        vm.prank(buyer);
        sale.buyBatch{value: 9 wei}(secondRecipients, secondAmounts);

        require(sale.soldTokens() == 15, "sold total");
        require(sale.remainingTokens() == 5, "remaining total");
        require(token.balanceOf(address(this)) == 6, "first recipient bal");
        require(token.balanceOf(buyer) == 5, "buyer recipient bal");
        require(token.balanceOf(address(0xCAFE)) == 4, "third recipient bal");
    }

    function testLengthMismatchReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 10);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1;

        try sale.buyBatch{value: 1 wei}(recipients, amounts) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)),
                "wrong error"
            );
        }
    }

    function testZeroAmountAndIncorrectPaymentRevert() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 3 wei, 10);
        token.mint(address(sale), 10);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0x99);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 0;

        try sale.buyBatch{value: 0}(recipients, amounts) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "wrong zero error"
            );
        }

        amounts[0] = 2;
        try sale.buyBatch{value: 5}(recipients, amounts) {
            revert("expected IncorrectPayment");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.IncorrectPayment.selector, 6, 5)),
                "wrong payment error"
            );
        }
    }

    function testSaleCapExceededReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 5);
        token.mint(address(sale), 10);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 3;
        amounts[1] = 3;

        try sale.buyBatch{value: 6}(recipients, amounts) {
            revert("expected SaleCapExceeded");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SaleCapExceeded.selector)),
                "wrong cap error"
            );
        }
        require(sale.soldTokens() == 0, "sold unchanged");
    }

    function testWithdrawProceedsOnlyTreasuryAndEmits() external {
        MockSaleToken token = new MockSaleToken();
        address treasury = address(0x7777);
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), treasury, 2 wei, 20);
        token.mint(address(sale), 20);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0xABCD);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 5;
        vm.deal(address(this), 10 wei);
        sale.buyBatch{value: 10 wei}(recipients, amounts);

        try sale.withdrawProceeds() {
            revert("expected Unauthorized");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)),
                "wrong auth error"
            );
        }

        vm.expectEmit(true, false, false, true, address(sale));
        emit ProceedsWithdrawn(treasury, 10);
        vm.prank(treasury);
        sale.withdrawProceeds();

        require(address(sale).balance == 0, "withdrawn");
        require(treasury.balance == 10, "treasury paid");
    }

    function testTokenTransferFailureReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 10);
        token.mint(address(sale), 10);
        token.setFailTransfers(true);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0x1234);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 2;

        try sale.buyBatch{value: 2}(recipients, amounts) {
            revert("expected TokenTransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector)),
                "wrong transfer error"
            );
        }
    }
}
