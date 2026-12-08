// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {PinecrestTierSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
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

contract PinecrestTierSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRecordedBuyerVolumeMatchesSoldForSingleBuyerLargePurchase() external {
        MockSaleToken token = new MockSaleToken();
        uint256 gross = (uint256(1) << 128) + 100 ether;
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0x9999), gross, gross);
        token.mint(address(sale), gross);
        vm.deal(address(this), 1 wei);

        sale.buy{value: 1 wei}();

        require(sale.sold() == gross, "sold mismatch");
        require(sale.purchasedBy(address(this)) == sale.sold(), "buyer volume truncated");
    }

    function testLargePurchaseKeepsBuyerInHighestTierForNextQuote() external {
        MockSaleToken token = new MockSaleToken();
        uint256 gross = (uint256(1) << 128) + 100 ether;
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), address(0x8888), gross + 1, gross + 1);
        token.mint(address(sale), gross + 1);
        vm.deal(address(this), 1 wei);

        sale.buy{value: 1 wei}();

        require(sale.currentTier(address(this)) == 2, "tier should stay highest");
        (, , , uint256 feeBps, uint8 tier) = sale.quote(1, address(this));
        require(tier == 2, "quote tier regressed");
        require(feeBps == 100, "quote fee regressed");
    }

    function testNativeProceedsAreRecoverableByTreasury() external {
        MockSaleToken token = new MockSaleToken();
        address treasury = address(0x7777);
        PinecrestTierSale sale = new PinecrestTierSale(IERC20(address(token)), treasury, 10, 1_000 ether);
        token.mint(address(sale), 1_000 ether);
        vm.deal(address(this), 1 ether);

        sale.buy{value: 3 ether / 1000}();
        uint256 held = address(sale).balance;
        require(held != 0, "a purchase must accumulate native proceeds");
        require(sale.sold() != 0, "a purchase must record sold tokens");

        vm.prank(address(0xBAD));
        try sale.withdrawProceeds() { revert("expected NotTreasury"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotTreasury.selector)));
        }
        require(address(sale).balance == held, "proceeds must stay until the treasury withdraws");

        uint256 treasuryBefore = treasury.balance;
        vm.prank(treasury);
        sale.withdrawProceeds();
        require(treasury.balance == treasuryBefore + held, "treasury must receive the accumulated proceeds");
        require(address(sale).balance == 0, "proceeds must leave the sale");
        require(sale.sold() != 0, "the sale record must survive the withdrawal");

        vm.prank(treasury);
        try sale.withdrawProceeds() { revert("expected NoProceeds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoProceeds.selector)));
        }
    }
}
