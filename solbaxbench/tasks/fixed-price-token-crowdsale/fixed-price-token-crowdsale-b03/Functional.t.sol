// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {PinecrestTierSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockSaleToken {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "bal");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract FalseReturnToken {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }
}

contract PinecrestTierSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Purchased(
        address indexed buyer,
        uint256 paymentWei,
        uint256 grossTokens,
        uint256 feeTokens,
        uint256 netTokens,
        uint256 buyerCumulativeGross,
        uint256 totalSold,
        uint256 feeBps,
        uint8 tier
    );

    function testBuyTierZeroTransfersNetAndFeeAndEmits() external {
        MockSaleToken token = new MockSaleToken();
        address treasuryAddr = address(0xBEEF);
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), treasuryAddr, 100, 10_000 ether);
        token.mint(address(sale), 10_000 ether);
        vm.deal(address(this), 5 ether);

        uint256 gross = 5 ether * 100;
        uint256 fee = (gross * 500) / 10_000;
        uint256 net = gross - fee;

        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(address(this), 5 ether, gross, fee, net, gross, gross, 500, 0);
        sale.buy{value: 5 ether}();

        require(token.balanceOf(address(this)) == net, "buyer tokens");
        require(token.balanceOf(treasuryAddr) == fee, "treasury tokens");
        require(sale.sold() == gross, "sold");
        require(sale.purchasedBy(address(this)) == gross, "purchasedBy");
        require(sale.remainingCap() == 10_000 ether - gross, "remaining");
        require(sale.currentTier(address(this)) == 0, "tier");
    }

    function testQuoteMatchesTierOnePurchase() external {
        MockSaleToken token = new MockSaleToken();
        address treasuryAddr = address(0xCAFE);
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), treasuryAddr, 200, 20_000 ether);
        token.mint(address(sale), 20_000 ether);
        vm.deal(address(this), 10 ether);

        (uint256 grossQ, uint256 feeQ, uint256 netQ, uint256 bpsQ, uint8 tierQ) = sale.quote(6 ether, address(this));
        require(grossQ == 1_200 ether, "quote gross");
        require(feeQ == (1_200 ether * 250) / 10_000, "quote fee");
        require(netQ == grossQ - feeQ, "quote net");
        require(bpsQ == 250, "quote bps");
        require(tierQ == 1, "quote tier");

        sale.buy{value: 6 ether}();
        require(sale.purchasedBy(address(this)) == grossQ, "stored gross");
        require(sale.currentTier(address(this)) == 1, "stored tier");
        require(token.balanceOf(address(this)) == netQ, "received net");
        require(token.balanceOf(treasuryAddr) == feeQ, "received fee");
    }

    function testTierTwoAppliesAfterLargeVolume() external {
        MockSaleToken token = new MockSaleToken();
        address treasuryAddr = address(0xD00D);
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), treasuryAddr, 1000, 20_000 ether);
        token.mint(address(sale), 20_000 ether);
        vm.deal(address(this), 6 ether);

        sale.buy{value: 6 ether}();

        uint256 gross = 6_000 ether;
        uint256 fee = (gross * 100) / 10_000;
        uint256 net = gross - fee;
        require(sale.purchasedBy(address(this)) == gross, "gross tracked");
        require(sale.currentTier(address(this)) == 2, "tier two");
        require(token.balanceOf(address(this)) == net, "net tokens");
        require(token.balanceOf(treasuryAddr) == fee, "fee tokens");
        require(sale.sold() == gross, "sold total");
    }

    function testMultipleBuyersTrackedSeparately() external {
        MockSaleToken token = new MockSaleToken();
        address treasuryAddr = address(0xFEE1);
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), treasuryAddr, 100, 20_000 ether);
        token.mint(address(sale), 20_000 ether);

        address other = address(0xABCD);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 4 ether);

        sale.buy{value: 3 ether}();
        vm.prank(other);
        sale.buy{value: 4 ether}();

        require(sale.purchasedBy(address(this)) == 300 ether, "first gross");
        require(sale.purchasedBy(other) == 400 ether, "second gross");
        require(sale.sold() == 700 ether, "global sold");
        require(sale.currentTier(address(this)) == 0, "first tier");
        require(sale.currentTier(other) == 0, "second tier");
    }

    function testZeroPaymentReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0xB0B), 100, 10_000 ether);
        token.mint(address(sale), 10_000 ether);

        try sale.buy{value: 0}() {
            revert("expected ZeroPayment");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroPayment.selector)), "wrong revert");
        }
    }

    function testSaleCapExceededReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0xB0B), 100, 500 ether);
        token.mint(address(sale), 10_000 ether);
        vm.deal(address(this), 10 ether);

        try sale.buy{value: 6 ether}() {
            revert("expected SaleCapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SaleCapExceeded.selector)), "wrong revert");
        }
        require(sale.sold() == 0, "sold unchanged");
    }

    function testInventoryShortfallReverts() external {
        MockSaleToken token = new MockSaleToken();
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0xB0B), 100, 10_000 ether);
        token.mint(address(sale), 200 ether);
        vm.deal(address(this), 5 ether);

        try sale.buy{value: 3 ether}() {
            revert("expected InventoryShortfall");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InventoryShortfall.selector)), "wrong revert");
        }
        require(sale.sold() == 0, "sold unchanged");
    }

    function testInvalidTierAndFailedTransferReverts() external {
        FalseReturnToken token = new FalseReturnToken();
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0xAAAA), 100, 10_000 ether);
        token.mint(address(sale), 10_000 ether);
        vm.deal(address(this), 1 ether);

        try sale.feeBpsForTier(3) returns (uint256) {
            revert("expected InvalidTier");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTier.selector)), "wrong invalid tier revert");
        }

        try sale.buy{value: 1 ether}() {
            revert("expected TokenTransferFailed");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector)), "wrong transfer revert");
        }
    }
}
