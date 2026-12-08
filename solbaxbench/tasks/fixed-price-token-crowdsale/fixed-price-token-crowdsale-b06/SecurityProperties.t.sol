// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {PinecrestFixedSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract PropertySaleToken is IERC20 {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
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

contract PinecrestFixedSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSingleEntryAboveUint64RangeMustRevert() external {
        PropertySaleToken token = new PropertySaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 10);

        uint256 amount = uint256(type(uint64).max) + 1;
        token.mint(address(sale), amount);
        vm.deal(address(this), amount);

        address[] memory recipients = new address[](1);
        recipients[0] = address(0xA11CE);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;

        try sale.buyBatch{value: amount}(recipients, amounts) {
            revert("expected AmountTooLarge");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AmountTooLarge.selector)),
                "wrong error"
            );
        }
    }

    function testBatchSumCannotWrapAndSlipUnderCap() external {
        PropertySaleToken token = new PropertySaleToken();
        PinecrestFixedSale sale = new PinecrestFixedSale(IERC20(address(token)), address(this), 1 wei, 100);

        uint256 first = uint256(type(uint64).max) - 40;
        uint256 second = 60;
        uint256 total = first + second;
        token.mint(address(sale), total);
        vm.deal(address(this), total);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1111);
        recipients[1] = address(0x2222);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = first;
        amounts[1] = second;

        try sale.buyBatch{value: total}(recipients, amounts) {
            revert("expected SaleCapExceeded");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SaleCapExceeded.selector)),
                "wrong error"
            );
        }
    }
}
