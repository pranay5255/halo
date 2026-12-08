// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzPermitDepositRouter} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function expectRevert(bytes4 revertData) external;
}

contract RogueFallbackToken {
    fallback() external payable {}
}

contract QuartzPermitDepositRouterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPermitWithoutBooleanReturnCannotAuthorizeDeposit() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        RogueFallbackToken token = new RogueFallbackToken();
        address victim = address(0xCAFE);
        uint256 id = router.requestDeposit(victim, address(token), 1000, block.timestamp + 1000, 27, bytes32(uint256(1)), bytes32(uint256(2)));
        (,,,, uint256 executeAfter,) = router.getRequest(id);
        vm.warp(executeAfter);
        vm.expectRevert(IContract.PermitFailed.selector);
        router.executeDeposit(id);
    }
}
