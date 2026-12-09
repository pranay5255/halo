// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelCapCurveLaunch} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract PropertyCurveToken {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function burn(address from, uint256 amount) external {
        require(balances[from] >= amount, "insufficient token balance");
        balances[from] -= amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract CurveReferralHelper {
    IContract private launch;
    bool private continued;

    function configure(IContract launch_) external {
        launch = launch_;
    }

    function enter() external {
        launch.buy{value: 1.1 ether}(1);
    }

    receive() external payable {
        if (msg.sender == address(launch) && !continued) {
            continued = true;
            launch.buy{value: 1.65 ether}(1);
        }
    }
}

contract SorrelCapCurveLaunchPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReserveMatchesSupplyAfterReferralCallback() external {
        PropertyCurveToken token = new PropertyCurveToken();
        CurveReferralHelper helper = new CurveReferralHelper();
        SorrelCapCurveLaunch launch = new SorrelCapCurveLaunch(
            address(token),
            address(0x9100),
            address(helper),
            10 ether,
            100 ether
        );

        helper.configure(launch);
        vm.deal(address(helper), 2.75 ether);
        helper.enter();

        require(launch.sold() == 2, "both purchases must mint one unit");
        require(launch.reserve() == 2.5 ether, "reserve must match the curve value of two units");
        require(
            launch.contributionOf(address(helper)) == 2.75 ether,
            "lifetime contribution must include both curve costs and referral payments"
        );
        require(launch.refundOf(address(helper)) == 0, "exact payments must leave no refund credit");
        require(token.balanceOf(address(helper)) == 2, "token balance must equal sold units");
        require(address(launch).balance == 2.5 ether, "unrefunded curve value must remain available");
    }
}
