// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LumenFeedAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1 ether; }
}

contract RefundBuyer {
    IContract private immutable sale;
    bool private attempted;
    constructor(IContract sale_) { sale = sale_; }
    function purchase() external {
        sale.buy{value: 1 ether + 1}(1);
    }
    receive() external payable {
        if (!attempted) {
            attempted = true;
            try sale.buy{value: 1 ether}(1) {} catch {}
        }
    }
}

contract LumenFeedAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRefundCallbackCannotSellBeyondInventory() external {
        PropertyToken token = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        LumenFeedAuction sale = new LumenFeedAuction(address(token), address(feed), 1, 100);
        token.mint(address(sale), 2);
        RefundBuyer buyer = new RefundBuyer(IContract(address(sale)));
        vm.deal(address(buyer), 2 ether + 1);
        buyer.purchase();
        require(token.balanceOf(address(buyer)) == 1, "inventory exceeded");
        require(sale.remaining() == 0, "inventory mismatch");
        require(sale.proceeds() == 1 ether, "proceeds mismatch");
    }
}
